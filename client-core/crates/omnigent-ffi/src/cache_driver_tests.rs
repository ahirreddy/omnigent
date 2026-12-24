//! On-disk cache, offline fallback, saved list early display, and eviction tests.

#![allow(
    clippy::too_many_lines,
    reason = "each test walks a multi-launch cache lifecycle end to end"
)]

use std::path::Path;
use std::sync::atomic::Ordering;

use futures::channel::mpsc;
use omnigent_core::message_cache::{
    self as cache, CacheScope, SavedConversation, SavedSessionList,
};
use omnigent_protocol::{ConversationItem, FromWire, SessionListItem, SessionSnapshot};
use serde_json::{Value, json as jv};

use crate::cache_driver::{STREAM_SAVE_DELAY_MS, SavedMsg};
use crate::engine::{Msg, lock};
use crate::events::{ConnectionPhase, CoreEvent};
use crate::message_cache::MessageCache;
use crate::sessions::{ProjectSummary, SessionListChange};
use crate::test_support::{
    Harness, LOCAL_SERVER, TempFolder, envelope_response, go_live, json, rows_from,
};

const SESSION: &str = "facbcc05b00f4321b98b1929d217abc5";

fn scope(user: &str) -> CacheScope {
    CacheScope::new(LOCAL_SERVER, user).unwrap()
}

fn page(items: &[(&str, &str, &str)], older: Option<&str>) -> String {
    let data: Vec<Value> = items
        .iter()
        .map(|(id, role, text)| jv!({"id": id, "type": "message", "role": role, "content": text}))
        .collect();
    jv!({"object": "list", "data": data, "has_more": older.is_some(), "last_id": older}).to_string()
}

fn route_session(harness: &Harness, items: &str) {
    harness.http.route(
        &format!("/v1/sessions/{SESSION}"),
        json(
            200,
            &envelope_response("sessions/recorded-session-get-no-items.json"),
        ),
    );
    harness
        .http
        .route(&format!("/v1/sessions/{SESSION}/items"), json(200, items));
    harness.http.route(
        &format!("/v1/sessions/{SESSION}/resources/environments/default/changes"),
        json(200, r#"{"entries":[]}"#),
    );
}

fn launch(folder: &TempFolder) -> Harness {
    let mut h = Harness::with_cache(&folder.0);
    h.local_server();
    assert!(matches!(
        h.connect_to(LOCAL_SERVER).unwrap(),
        ConnectionPhase::Connected { .. }
    ));
    h
}

fn saved_conversation(folder: &TempFolder) -> Option<SavedConversation> {
    let bytes = std::fs::read(folder.0.join(scope("local").conversation_path(SESSION))).ok()?;
    Some(cache::decode_conversation(&bytes, SESSION).unwrap())
}

#[test]
fn offline_reconnect_sign_out_and_streamed_saves() {
    let folder = TempFolder::new("cache-driver");
    let first_page = page(
        &[
            ("msg_4", "assistant", "Answer"),
            ("msg_3", "user", "Question"),
        ],
        Some("msg_3"),
    );
    let mut first = launch(&folder);
    route_session(&first, &first_page);
    first.core.open_session(SESSION.into());
    first.pump();
    go_live(&mut first);
    first.http.route(
        &format!("/v1/sessions/{SESSION}/items"),
        json(
            200,
            &page(
                &[
                    ("msg_2", "assistant", "Earlier"),
                    ("msg_1", "user", "First"),
                ],
                Some("msg_1"),
            ),
        ),
    );
    first.core.load_older_history(SESSION.into());
    first.pump();
    first.core.flush_message_cache();
    assert_eq!(
        first
            .events
            .all()
            .iter()
            .filter(|e| matches!(e, CoreEvent::Error { .. }))
            .count(),
        0
    );

    // Offline shows saved copy; reconnect lets server state win.
    let mut h = Harness::with_cache(&folder.0);
    h.http.offline.store(true, Ordering::SeqCst);
    assert!(h.connect_to(LOCAL_SERVER).is_err());
    h.core.open_session(SESSION.into());
    h.pump();
    let mut events = h.events.take();

    h.http.offline.store(false, Ordering::SeqCst);
    h.local_server();
    route_session(
        &h,
        &page(
            &[
                ("msg_5", "assistant", "New"),
                ("msg_4", "assistant", "Edited"),
            ],
            Some("msg_4"),
        ),
    );
    assert!(matches!(
        h.connect_to(LOCAL_SERVER).unwrap(),
        ConnectionPhase::Connected { .. }
    ));
    go_live(&mut h);
    let reconnected = h.events.take();
    let connected_pos = reconnected
        .iter()
        .position(|e| {
            matches!(
                e,
                CoreEvent::ConnectionChanged {
                    phase: ConnectionPhase::Connected { .. }
                }
            )
        })
        .unwrap();
    let online_pos = reconnected
        .iter()
        .position(|e| *e == CoreEvent::OfflineChanged { server_url: None })
        .unwrap();
    assert!(connected_pos < online_pos);
    events.extend(reconnected);
    let texts: Vec<_> = rows_from(&events, SESSION)
        .into_iter()
        .map(|r| r.text)
        .collect();
    assert_eq!(texts, ["First", "Earlier", "Question", "Edited", "New"]);
    h.core.flush_message_cache();
    let ids: Vec<_> = saved_conversation(&folder)
        .unwrap()
        .newest
        .into_iter()
        .map(|i| i.id)
        .collect();
    assert_eq!(ids, ["msg_4", "msg_5"]);

    // Streamed commits debounce then flush on close.
    let (sink, _, _) = h.streams.last();
    let done = |id: &str| {
        format!(
        "event: response.output_item.done\ndata: {}\n\n",
        jv!({"type": "response.output_item.done", "item": {"id": id, "type": "message", "role": "assistant", "content": id}})
    ).into_bytes()
    };
    sink.chunk(done("msg_6"));
    h.pump();
    h.core.flush_message_cache();
    assert_eq!(saved_conversation(&folder).unwrap().newest.len(), 2);
    h.advance(STREAM_SAVE_DELAY_MS);
    h.core.flush_message_cache();
    assert_eq!(saved_conversation(&folder).unwrap().newest.len(), 3);
    sink.chunk(done("msg_7"));
    h.pump();
    h.core.close_session(SESSION.into());
    h.pump();
    h.core.flush_message_cache();
    assert_eq!(saved_conversation(&folder).unwrap().newest.len(), 4);

    // Sign-out wipes account cache and last-account marker.
    h.call(|c| async move { c.sign_out().await }).unwrap();
    h.core.flush_message_cache();
    assert!(!folder.0.join(scope("local").account_dir()).exists());
    assert!(
        !folder
            .0
            .join(cache::last_account_path(scope("local").server_key()))
            .exists()
    );
}

#[test]
fn saved_list_shows_early_stays_offline_and_ends_on_disconnect() {
    let folder = TempFolder::new("saved-list");
    let list_of = |id: &str| {
        jv!({"data": [{"id": id, "status": "idle", "created_at": 1, "updated_at": 1, "permission_level": 4}], "last_id": id, "has_more": false}).to_string()
    };
    let setup = |folder: &TempFolder| {
        let h = Harness::with_cache(&folder.0);
        h.local_server();
        h.http.route("/v1/sessions", json(200, &list_of("a")));
        h.http.route(
            "/v1/sessions/projects",
            json(200, r#"[{"id":"p1","name":"Alpha"}]"#),
        );
        h.http.route(
            "/v1/projects/order",
            json(
                200,
                r#"{"sort_mode":"manual","ordered_project_ids":["p1"]}"#,
            ),
        );
        h.http.route_query(
            "/v1/sessions",
            "project",
            "Alpha",
            json(200, &list_of("f1")),
        );
        h.core.set_open_project_folders(vec!["p1".into()]);
        h
    };
    let mut first = setup(&folder);
    first.connect_to(LOCAL_SERVER).unwrap();
    first.core.flush_message_cache();

    let shown_ev = CoreEvent::SavedListShown {
        server_url: Some(LOCAL_SERVER.into()),
        viewer_id: Some("local".into()),
    };
    let ended_ev = CoreEvent::SavedListShown {
        server_url: None,
        viewer_id: None,
    };
    let resets = |events: &[CoreEvent]| -> Vec<Vec<String>> {
        events
            .iter()
            .filter_map(|e| match e {
                CoreEvent::SessionListChanged {
                    change: SessionListChange::Reset { sessions },
                } => Some(sessions.iter().map(|s| s.id.clone()).collect()),
                _ => None,
            })
            .collect()
    };

    // Launch shows saved list + projects while manifest is held, then swaps once.
    let mut second = setup(&folder);
    let manifest = second.http.hold("/.well-known/omnigent.json");
    let conn = second.start({
        let c = second.core.clone();
        async move { c.connect(LOCAL_SERVER.into(), None).await }
    });
    let mut early_paths: Vec<_> = lock(&second.http.requests)
        .iter()
        .map(|r| url::Url::parse(&r.url).unwrap().path().to_owned())
        .collect();
    early_paths.sort();
    assert_eq!(early_paths, ["/.well-known/omnigent.json", "/v1/info"]);
    let early = second.events.take();
    assert!(early.contains(&shown_ev) && early.contains(&CoreEvent::SessionListLoaded));
    assert_eq!(resets(&early), [["a", "f1"]]);
    assert!(early.iter().any(|e| matches!(e, CoreEvent::ProjectsLoaded { projects, .. } if projects == &[ProjectSummary { id: Some("p1".into()), name: "Alpha".into(), icon: None, muted: false }])));
    second.advance(crate::connection::RECENT_READ_MS);
    drop(manifest);
    second.pump();
    assert!(conn.borrow_mut().take().unwrap().is_ok());
    assert_eq!(second.http.count("/v1/info"), 2);
    let after = second.events.take();
    assert_eq!(resets(&after), [["a", "f1"]]);
    assert!(after.contains(&ended_ev));

    // Unreachable server transitions saved list into offline mode without resetting twice.
    let mut offline = Harness::with_cache(&folder.0);
    offline.http.offline.store(true, Ordering::SeqCst);
    assert!(offline.connect_to(LOCAL_SERVER).is_err());
    let off_ev = offline.events.take();
    assert_eq!(resets(&off_ev).len(), 1);
    assert!(off_ev.contains(&CoreEvent::OfflineChanged {
        server_url: Some(LOCAL_SERVER.into())
    }));

    // Disconnect ends saved list immediately.
    let mut third = setup(&folder);
    let gate = third.http.hold("/.well-known/omnigent.json");
    let _c = third.start({
        let c = third.core.clone();
        async move { c.connect(LOCAL_SERVER.into(), None).await }
    });
    third.events.take();
    third.core.disconnect();
    third.pump();
    assert!(third.events.take().contains(&ended_ev));
    drop(gate);
    third.pump();
}

fn count_files(dir: &Path) -> Vec<String> {
    let mut out = Vec::new();
    for entry in std::fs::read_dir(dir).unwrap() {
        let p = entry.unwrap().path();
        if p.is_dir() {
            out.extend(count_files(&p));
        } else {
            out.push(p.to_string_lossy().into_owned());
        }
    }
    out
}

#[test]
fn message_cache_atomic_write_lru_eviction_and_forgetting() {
    let conv = |id: &str, at: u64| SavedConversation {
        saved_at_ms: at,
        session: SessionSnapshot::from_json(
            format!(r#"{{"id":"{id}","status":"idle","created_at":1}}"#).as_bytes(),
        )
        .unwrap(),
        older: Vec::new(),
        newest: vec![
            ConversationItem::from_json(
                br#"{"id":"msg_1","type":"message","role":"assistant","content":"Saved"}"#,
            )
            .unwrap(),
        ],
        older_cursor: None,
    };
    let assert_clean = |rx: &mut mpsc::UnboundedReceiver<Msg>| {
        while let Ok(msg) = rx.try_recv() {
            assert!(!matches!(msg, Msg::Saved(SavedMsg::Failed { .. })));
        }
    };

    // Atomic write, readback, and no temp/plaintext filenames.
    let folder = TempFolder::new("mc-write");
    let (tx, mut rx) = mpsc::unbounded();
    let store = MessageCache::with_cap(&folder.0, tx, cache::MAX_CACHE_BYTES);
    let acct = scope("local");
    store.save_conversation(&acct, "conv_a", conv("conv_a", 5));
    store.save_conversation(&acct, "conv_a", conv("conv_a", 6));
    let list = SavedSessionList {
        saved_at_ms: 7,
        rows: vec![
            SessionListItem::from_json(br#"{"id":"conv_a","status":"idle","created_at":1}"#)
                .unwrap(),
        ],
        projects: None,
        viewer_id: None,
    };
    store.save_list(&acct, list.clone());
    store.save_last_account(&acct, 8);
    store.flush();
    assert_eq!(
        store.read_conversation(&acct, "conv_a").unwrap(),
        Some(conv("conv_a", 6))
    );
    assert_eq!(store.read_list(&acct).unwrap(), Some(list));
    assert_eq!(
        store.read_last_account(acct.server_key()).unwrap(),
        Some(acct.account_key().to_owned())
    );
    let files = count_files(&folder.0);
    assert_eq!(files.len(), 3);
    assert!(files.iter().all(|f| {
        !f.contains("conv_a")
            && !Path::new(f)
                .extension()
                .is_some_and(|ext| ext.eq_ignore_ascii_case("tmp"))
    }));
    assert_clean(&mut rx);

    // LRU eviction drops least recently used after touch.
    let evict_dir = TempFolder::new("mc-evict");
    let size = u64::try_from(
        cache::encode_conversation(&conv("conv_a", 1))
            .unwrap()
            .len(),
    )
    .unwrap();
    let (tx2, mut rx2) = mpsc::unbounded();
    let store2 = MessageCache::with_cap(&evict_dir.0, tx2, size * 3 + size / 2);
    for (i, id) in ["conv_a", "conv_b", "conv_c"].iter().enumerate() {
        store2.save_conversation(&acct, id, conv(id, 1_000 * (u64::try_from(i).unwrap() + 1)));
        store2.flush();
    }
    store2.touch_conversation(&acct, "conv_a", 4_000);
    store2.save_conversation(&acct, "conv_d", conv("conv_d", 5_000));
    store2.flush();
    assert!(store2.read_conversation(&acct, "conv_a").unwrap().is_some());
    assert!(store2.read_conversation(&acct, "conv_b").unwrap().is_none());
    assert!(store2.read_conversation(&acct, "conv_c").unwrap().is_some());
    assert!(store2.read_conversation(&acct, "conv_d").unwrap().is_some());
    assert_clean(&mut rx2);

    // Forget account / server isolation.
    let forget_dir = TempFolder::new("mc-forget");
    let (tx3, mut rx3) = mpsc::unbounded();
    let store3 = MessageCache::with_cap(&forget_dir.0, tx3, cache::MAX_CACHE_BYTES);
    let (ada, grace, other) = (
        scope("ada"),
        scope("grace"),
        CacheScope::new("https://omnigent.example.com", "ada").unwrap(),
    );
    for a in [&ada, &grace, &other] {
        store3.save_conversation(a, "conv_a", conv("conv_a", 1));
    }
    store3.save_last_account(&ada, 2);
    store3.forget_account(&ada);
    store3.flush();
    assert_eq!(store3.read_conversation(&ada, "conv_a").unwrap(), None);
    assert!(
        store3
            .read_conversation(&grace, "conv_a")
            .unwrap()
            .is_some()
    );
    store3.forget_server(grace.server_key().to_owned());
    store3.flush();
    assert_eq!(store3.read_conversation(&grace, "conv_a").unwrap(), None);
    assert!(
        store3
            .read_conversation(&other, "conv_a")
            .unwrap()
            .is_some()
    );
    assert_clean(&mut rx3);
}
