//! On-disk cache, offline fallback, saved list early display, and eviction tests.

#![allow(
    clippy::too_many_lines,
    reason = "each test walks a multi-launch cache lifecycle end to end"
)]

use std::sync::atomic::Ordering;

use futures::channel::mpsc;
use omnigent_core::message_cache::{self as cache, CacheScope, SavedConversation};
use omnigent_protocol::{ConversationItem, FromWire, SessionSnapshot};
use serde_json::{Value, json as jv};

use crate::cache_driver::{STREAM_SAVE_DELAY_MS, SavedMsg};
use crate::engine::Msg;
use crate::events::{ConnectionPhase, CoreEvent};
use crate::message_cache::MessageCache;
use crate::test_support::{
    Harness, LOCAL_SERVER, RECORDED_SESSION as SESSION, TempFolder, go_live, json, list_json,
    resets, row_json, rows_from,
};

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

fn saved_conversation(folder: &TempFolder) -> Option<SavedConversation> {
    let bytes = std::fs::read(folder.0.join(scope("local").conversation_path(SESSION))).ok()?;
    Some(cache::decode_conversation(&bytes, SESSION).unwrap())
}

#[test]
fn offline_reconnect_sign_out_and_streamed_saves() {
    let folder = TempFolder::new("cache-driver");
    let mut first = Harness::with_cache(&folder.0);
    first.local_server();
    first.connect_to(LOCAL_SERVER).unwrap();
    first.route_recorded_session(
        SESSION,
        &page(
            &[
                ("msg_4", "assistant", "Answer"),
                ("msg_3", "user", "Question"),
            ],
            Some("msg_3"),
        ),
    );
    first.open_live(SESSION);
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

    let mut h = Harness::with_cache(&folder.0);
    h.http.offline.store(true, Ordering::SeqCst);
    assert!(h.connect_to(LOCAL_SERVER).is_err());
    h.core.open_session(SESSION.into());
    h.pump();
    let mut events = h.events.take();

    h.http.offline.store(false, Ordering::SeqCst);
    h.local_server();
    h.route_recorded_session(
        SESSION,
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
    events.extend(h.events.take());
    let texts: Vec<_> = rows_from(&events, SESSION)
        .into_iter()
        .map(|r| r.text)
        .collect();
    assert_eq!(texts, ["First", "Earlier", "Question", "Edited", "New"]);

    let (sink, _, _) = h.streams.last();
    let done = |id: &str| {
        format!("event: response.output_item.done\ndata: {}\n\n", jv!({"type": "response.output_item.done", "item": {"id": id, "type": "message", "role": "assistant", "content": id}})).into_bytes()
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

    h.call(|c| async move { c.sign_out().await }).unwrap();
    h.core.flush_message_cache();
    assert!(!folder.0.join(scope("local").account_dir()).exists());
}

#[test]
fn saved_list_shows_early_and_lru_eviction() {
    let folder = TempFolder::new("saved-list");
    let setup = |folder: &TempFolder| {
        let h = Harness::with_cache(&folder.0);
        h.local_server();
        h.http.route(
            "/v1/sessions",
            json(200, &list_json(&[row_json("a", false)], false)),
        );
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
            json(200, &list_json(&[row_json("f1", false)], false)),
        );
        h.core.set_open_project_folders(vec!["p1".into()]);
        h
    };
    let mut first = setup(&folder);
    first.connect_to(LOCAL_SERVER).unwrap();
    first.core.flush_message_cache();

    let shown = CoreEvent::SavedListShown {
        server_url: Some(LOCAL_SERVER.into()),
        viewer_id: Some("local".into()),
    };
    let ended = CoreEvent::SavedListShown {
        server_url: None,
        viewer_id: None,
    };
    let mut second = setup(&folder);
    let manifest = second.http.hold("/.well-known/omnigent.json");
    let conn = second.start({
        let c = second.core.clone();
        async move { c.connect(LOCAL_SERVER.into(), None).await }
    });
    let early = second.events.take();
    assert!(early.contains(&shown) && resets(&early) == [["a", "f1"]]);
    drop(manifest);
    second.pump();
    assert!(conn.borrow_mut().take().unwrap().is_ok());
    let after = second.events.take();
    assert!(resets(&after) == [["a", "f1"]] && after.contains(&ended));

    let mut offline = Harness::with_cache(&folder.0);
    offline.http.offline.store(true, Ordering::SeqCst);
    assert!(offline.connect_to(LOCAL_SERVER).is_err());
    assert!(offline.events.take().contains(&CoreEvent::OfflineChanged {
        server_url: Some(LOCAL_SERVER.into())
    }));

    // Atomic write, LRU eviction after touch, and account isolation.
    let saved_conv = |id: &str, at: u64| SavedConversation {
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
    let evict_dir = TempFolder::new("mc-evict");
    let size = u64::try_from(
        cache::encode_conversation(&saved_conv("conv_a", 1))
            .unwrap()
            .len(),
    )
    .unwrap();
    let (tx, mut rx) = mpsc::unbounded();
    let store = MessageCache::with_cap(&evict_dir.0, tx, size * 3 + size / 2);
    let acct = scope("local");
    for (i, id) in ["conv_a", "conv_b", "conv_c"].iter().enumerate() {
        store.save_conversation(
            &acct,
            id,
            saved_conv(id, 1_000 * (u64::try_from(i).unwrap() + 1)),
        );
        store.flush();
    }
    store.touch_conversation(&acct, "conv_a", 4_000);
    store.save_conversation(&acct, "conv_d", saved_conv("conv_d", 5_000));
    store.flush();
    assert!(
        store.read_conversation(&acct, "conv_a").unwrap().is_some()
            && store.read_conversation(&acct, "conv_b").unwrap().is_none()
    );
    store.forget_account(&acct);
    store.flush();
    assert_eq!(store.read_conversation(&acct, "conv_a").unwrap(), None);
    while let Ok(msg) = rx.try_recv() {
        assert!(!matches!(msg, Msg::Saved(SavedMsg::Failed { .. })));
    }
}
