//! Engine, stream, updates socket, older history, attention, and read-driver FFI tests.

#![allow(
    clippy::too_many_lines,
    reason = "end-to-end driver journeys verify ordering across multiple async steps"
)]

use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, Weak};

use serde_json::{Value, json as jv};

use crate::client::ClientCore;
use crate::engine::{WATCH_COALESCE_MS, lock};
use crate::events::{
    ChangedFilesUpdate, ConnectionPhase, CoreEvent, CoreListener, ErrorScope, LinkState,
    NotificationKind,
};
use crate::host::{ConnectionFailure, SocketEnd, SocketMessage};
use crate::sessions::SessionListChange;
use crate::test_support::{
    HEARTBEAT, Harness, LOCAL_SERVER, RECORDED_SESSION as SESSION, Recorder, TempFolder, connected,
    event_stream_head, fixture, json, offline_failure, phases, rows_from,
};
use crate::transcript::RowRole;

const EMPTY_ITEMS: &str = r#"{"object":"list","data":[],"has_more":false}"#;

fn live_session() -> Harness {
    let mut h = connected();
    h.route_recorded_session(SESSION, EMPTY_ITEMS);
    h.open_live(SESSION);
    h
}

fn items_page(frames: &[Value]) -> String {
    let mut items: Vec<Value> = Vec::new();
    for data in frames {
        let item = match data["type"].as_str() {
            Some("response.output_item.done") => data["item"].clone(),
            Some("session.input.consumed") => {
                let mut item = data["data"]["data"].clone();
                item["id"] = data["data"]["item_id"].clone();
                item["type"] = data["data"]["type"].clone();
                item
            }
            _ => continue,
        };
        let key = |v: &Value| {
            v.get("call_id")
                .filter(|_| v["type"] == "function_call")
                .unwrap_or_else(|| &v["id"])
                .clone()
        };
        items.retain(|existing| key(existing) != key(&item));
        items.push(item);
    }
    items.reverse();
    jv!({"object": "list", "data": items, "has_more": false}).to_string()
}

#[test]
fn connect_stream_turn_stall_reconnect_and_unauthorized() {
    let mut h = connected();
    let p = phases(&h.events.all());
    assert!(
        matches!(p.last(), Some(ConnectionPhase::Connected { server }) if server.user_id == "local")
    );

    h.route_recorded_session(SESSION, EMPTY_ITEMS);
    h.core.open_session(SESSION.into());
    h.pump();
    let (sink, handle, req) = h.streams.last();
    assert!(req.url.ends_with(&format!("/v1/sessions/{SESSION}/stream")));
    sink.response(200, event_stream_head());
    let frames: Vec<(Value, String)> = fixture("sse/recorded-turn-text-tool-completion.jsonl")
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| {
            let f: Value = serde_json::from_str(l).unwrap();
            (
                f["data"].clone(),
                format!("{}\n\n", f["raw"].as_str().unwrap()),
            )
        })
        .collect();
    for (i, (_, raw)) in frames.iter().enumerate() {
        let committed: Vec<_> = frames[..=i].iter().map(|(d, _)| d.clone()).collect();
        h.http.route(
            &format!("/v1/sessions/{SESSION}/items"),
            json(200, &items_page(&committed)),
        );
        let mid = raw.len() / 2;
        sink.chunk(raw.as_bytes()[..mid].to_vec());
        sink.chunk(raw.as_bytes()[mid..].to_vec());
        h.pump();
    }
    let all = h.events.all();
    let hydrated = all
        .iter()
        .position(|e| {
            *e == CoreEvent::SessionHydrated {
                session_id: SESSION.into(),
            }
        })
        .unwrap();
    assert!(matches!(
        all[..hydrated]
            .iter()
            .rev()
            .find(|e| !matches!(e, CoreEvent::DecisionsChanged { .. })),
        Some(CoreEvent::TranscriptChanged { .. })
    ));
    let rows = rows_from(&all, SESSION);
    let visible: Vec<_> = rows.iter().filter(|r| !r.is_activity_only).collect();
    assert_eq!(
        (visible.len(), visible[0].role, visible[3].text.as_str()),
        (4, RowRole::User, "The command printed fixture-hello.")
    );
    assert!(!all.iter().any(|e| matches!(e, CoreEvent::Error { .. })));

    h.advance(45_000);
    assert_eq!(handle.cancels.load(Ordering::SeqCst), 1);
    h.advance(6_000);
    assert_eq!(h.streams.count(), 2);
    let (sink2, _, _) = h.streams.last();
    sink2.response(401, Vec::new());
    sink2.finish(None);
    h.pump();
    assert!(h.events.all().iter().any(|e| matches!(
        e,
        CoreEvent::ConnectionChanged {
            phase: ConnectionPhase::SignInRequired {
                reason: Some(_),
                ..
            }
        }
    )));
}

#[test]
fn updates_socket_elicitation_badge_and_foreground() {
    let mut h = connected();
    let (_, sink, socket) = h.sockets.last();
    sink.opened();
    h.advance(WATCH_COALESCE_MS);
    let watch: Value = serde_json::from_str(lock(&socket.sent).last().unwrap()).unwrap();
    assert_eq!(
        (
            watch["type"].as_str(),
            watch["session_ids"].as_array().unwrap().len()
        ),
        (Some("watch"), 3)
    );

    h.events.take();
    sink.message(SocketMessage::Text(
        r#"{"type":"mystery","secret":"x"}"#.into(),
    ));
    h.pump();
    let ev = h.events.take();
    assert!(
        ev.contains(&CoreEvent::UnknownUpdate {
            frame_type: "mystery".into()
        }) && ev.contains(&CoreEvent::UpdatesLinkChanged {
            state: LinkState::Live
        })
    );

    h.core.set_notifications_allowed(true);
    h.pump();
    let mut row = jv!({"id":"asking","status":"running","title":"asking","created_at":1,"updated_at":2,"permission_level":4});
    sink.message(SocketMessage::Text(
        jv!({"type":"changed","items":[row.clone()]}).to_string(),
    ));
    h.pump();
    h.events.take();
    row["pending_elicitations_count"] = jv!(1);
    sink.message(SocketMessage::Text(
        jv!({"type":"changed","items":[row]}).to_string(),
    ));
    h.pump();
    let ev = h.events.take();
    assert!(ev.iter().any(|e| matches!(e, CoreEvent::Notification { notification } if notification.kind == NotificationKind::Approval)));
    assert!(ev.iter().any(|e| matches!(e, CoreEvent::BadgeChanged { session_ids } if session_ids == &["asking".to_owned()])));
    h.core.set_view(Some("asking".into()), true);
    h.pump();
    assert!(
        h.events.take().iter().any(
            |e| matches!(e, CoreEvent::BadgeChanged { session_ids } if session_ids.is_empty())
        )
    );

    h.route_recorded_session(SESSION, EMPTY_ITEMS);
    h.open_live(SESSION);
    let (stream_sink, _, _) = h.streams.last();
    sink.ended(SocketEnd::Failed {
        failure: offline_failure(),
    });
    stream_sink.finish(Some(offline_failure()));
    h.pump();
    let (sockets, streams) = (h.sockets.count(), h.streams.count());
    h.core.foreground();
    h.pump();
    assert_eq!(
        (h.sockets.count(), h.streams.count()),
        (sockets + 1, streams + 1)
    );
}

#[test]
fn older_history_side_effects_and_demo() {
    let mut h = connected();
    h.route_recorded_session(SESSION, EMPTY_ITEMS);
    let items = format!("/v1/sessions/{SESSION}/items");
    let page = |ids: &[&str], more: bool| {
        let data: Vec<_> = ids
            .iter()
            .map(|id| jv!({"id": id, "type": "message", "role": "assistant", "content": id}))
            .collect();
        jv!({"data": data, "has_more": more, "last_id": ids.last()}).to_string()
    };
    h.http
        .route(&items, json(200, &page(&["msg_3", "msg_2"], true)));
    h.http.route_query(
        &items,
        "after",
        "msg_2",
        json(200, &page(&["msg_1"], false)),
    );
    h.open_live(SESSION);
    assert_eq!(h.http.count(&items), 2);
    h.http
        .route_query(&items, "after", "msg_2", json(503, "{}"));
    h.core.load_older_history(SESSION.into());
    h.pump();
    let ids: Vec<_> = rows_from(&h.events.all(), SESSION)
        .into_iter()
        .map(|r| r.id)
        .collect();
    assert_eq!(ids, ["msg_1", "msg_2", "msg_3"]);

    h.http.route(&format!("/v1/sessions/{SESSION}/resources/environments/default/changes"), json(200, r#"{"object":"list","data":[{"path":"src/a.rs","status":"modified"}],"has_more":false}"#));
    h.events.take();
    let (sink, _, _) = h.streams.last();
    for frame in [
        format!("event: session.changed_files.invalidated\ndata: {{\"type\":\"session.changed_files.invalidated\",\"session_id\":\"{SESSION}\",\"environment_id\":\"default\"}}\n\n"),
        format!("event: session.journal.appended\ndata: {{\"type\":\"session.journal.appended\",\"conversation_id\":\"{SESSION}\",\"entry\":{{\"id\":\"p1\",\"position\":0,\"created_at\":1795080000,\"scheduled_task_run_id\":null,\"step\":null,\"author\":{{\"type\":\"agent\"}},\"kind\":\"plan\",\"content\":{{\"version\":1,\"name\":\"Ship\",\"steps\":[],\"graph_revision\":\"r1\"}},\"workflow_id\":null}}}}\n\n"),
        "event: browser.action_request\ndata: {\"type\":\"browser.action_request\",\"action_id\":\"baction_1\",\"action\":\"navigate\",\"args\":{\"url\":\"https://example.com\"}}\n\n".into(),
        "event: browser.action_request\ndata: {\"type\":\"browser.action_request\",\"action_id\":\"baction_1\",\"action\":\"navigate\",\"args\":{\"url\":\"https://example.com\"}}\n\n".into(),
    ] {
        sink.chunk(frame.into_bytes());
    }
    h.pump();
    let ev = h.events.take();
    assert!(ev.iter().any(|e| matches!(e, CoreEvent::ChangedFiles { update: ChangedFilesUpdate::Loaded(f), .. } if f[0].path == "src/a.rs")));
    assert!(ev.iter().any(|e| matches!(e, CoreEvent::SessionJournalAppended { entry: Some(entry), .. } if entry.id == "p1")));
    assert_eq!(
        ev.iter()
            .filter(|e| matches!(e, CoreEvent::BrowserActionRequested { .. }))
            .count(),
        1
    );

    let mut demo = Harness::demo();
    demo.connect_to("").unwrap();
    let first_id = demo
        .events
        .all()
        .into_iter()
        .find_map(|e| match e {
            CoreEvent::SessionListChanged {
                change: SessionListChange::Reset { sessions },
            } => Some(sessions[0].id.clone()),
            _ => None,
        })
        .unwrap();
    demo.core.open_session(first_id.clone());
    demo.pump();
    assert_ne!(rows_from(&demo.events.all(), &first_id).len(), 0);
}

struct Reentrant {
    core: Mutex<Option<Weak<ClientCore>>>,
    own_id: AtomicU64,
    seen: AtomicUsize,
}
impl CoreListener for Reentrant {
    fn on_event(&self, _event: CoreEvent) {
        self.seen.fetch_add(1, Ordering::SeqCst);
        let weak = lock(&self.core).clone();
        if let Some(core) = weak.and_then(|c| c.upgrade()) {
            core.unsubscribe(self.own_id.load(Ordering::SeqCst));
            core.subscribe(Arc::new(Recorder::default()));
            core.close_session(SESSION.into());
            core.disconnect();
            *lock(&self.core) = None;
        }
    }
}

#[test]
fn late_callbacks_reentrant_listener_shutdown_and_read_driver() {
    let mut h = live_session();
    let (old_sink, _, _) = h.streams.last();
    h.core.close_session(SESSION.into());
    h.pump();
    h.open_live(SESSION);
    let (_, new_handle, _) = h.streams.last();
    h.events.take();
    old_sink.chunk(HEARTBEAT.to_vec());
    old_sink.finish(Some(ConnectionFailure::Cancelled));
    h.pump();
    assert_eq!(new_handle.cancels.load(Ordering::SeqCst), 0);

    let listener = Arc::new(Reentrant {
        core: Mutex::new(Some(Arc::downgrade(&h.core))),
        own_id: AtomicU64::new(0),
        seen: AtomicUsize::new(0),
    });
    listener
        .own_id
        .store(h.core.subscribe(listener.clone()), Ordering::SeqCst);
    h.core.refresh_sessions();
    h.pump();
    assert_eq!(
        (
            listener.seen.load(Ordering::SeqCst),
            phases(&h.events.all()).pop()
        ),
        (1, Some(ConnectionPhase::Disconnected))
    );

    let mut h2 = live_session();
    let (_, handle, _) = h2.streams.last();
    let (_, _, socket) = h2.sockets.last();
    h2.core.shutdown();
    h2.pump();
    assert_eq!(
        (
            handle.cancels.load(Ordering::SeqCst),
            lock(&socket.closes).len()
        ),
        (1, 1)
    );
    assert!(
        h2.call(|c| async move { c.mark_session_seen(SESSION.into()).await })
            .is_err()
    );

    let unread = |events: &[CoreEvent]| -> Vec<Vec<String>> {
        events
            .iter()
            .filter_map(|e| match e {
                CoreEvent::UnreadChanged { session_ids } => Some(session_ids.clone()),
                _ => None,
            })
            .collect()
    };
    let folder = TempFolder::new("read-driver-device-marks");
    let launch = || {
        let mut h = Harness::with_cache(&folder.0);
        h.local_server();
        h.http.route("/v1/sessions", json(200, r#"{"object":"list","data":[{"id":"conv_a","status":"idle","title":"A","created_at":1,"updated_at":100,"permission_level":4}],"has_more":false}"#));
        h.call(|c| async move { c.connect(LOCAL_SERVER.into(), Some("local".into())).await })
            .unwrap();
        h
    };
    let mut first = launch();
    first.http.route_method(
        "PUT",
        "/v1/sessions/conv_a/read-state",
        json(500, r#"{"detail":"boom"}"#),
    );
    first
        .call(|c| async move { c.set_session_unread("conv_a".into(), true).await })
        .unwrap();
    first.core.set_view(Some("conv_a".into()), true);
    first.pump();
    assert!(first.events.take().iter().any(|e| matches!(
        e,
        CoreEvent::Error {
            scope: ErrorScope::Session { .. },
            ..
        }
    )));
    first.core.flush_message_cache();
    drop(first);
    let second = launch();
    assert_eq!(unread(&second.events.take()), [["conv_a"]]);
}
