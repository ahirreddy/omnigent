//! Engine, stream, updates socket, older history, attention, and read-driver FFI tests.

#![allow(
    clippy::too_many_lines,
    reason = "end-to-end driver journeys verify ordering across multiple async steps"
)]

use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, Weak};

use futures::future::AbortHandle;
use omnigent_core::SessionError;
use omnigent_core::realtime::{AttemptId, UpdatesOutput, updates::WatchError};

use crate::client::ClientCore;
use crate::connection::UrlPolicy;
use crate::engine::{Socket, WATCH_COALESCE_MS, lock};
use crate::events::{
    ChangedFilesUpdate, ConnectionPhase, CoreEvent, CoreListener, ErrorScope, LinkState,
    NotificationKind,
};
use crate::host::{ConnectionFailure, SocketEnd, SocketMessage};
use crate::sessions::SessionListChange;
use crate::sync::ConversationSync;
use crate::test_support::{
    FakeHandle, FakeSocket, HEARTBEAT, Harness, LOCAL_SERVER, Recorder, TempFolder, connected,
    envelope_response, event_stream_head, fixture, go_live, json, phases, rows_from,
};
use crate::transcript::RowRole;

const SESSION: &str = "facbcc05b00f4321b98b1929d217abc5";

fn route_session(harness: &Harness) {
    harness.http.route(
        &format!("/v1/sessions/{SESSION}"),
        json(
            200,
            &envelope_response("sessions/recorded-session-get-no-items.json"),
        ),
    );
    harness.http.route(
        &format!("/v1/sessions/{SESSION}/items"),
        json(200, r#"{"object":"list","data":[],"has_more":false}"#),
    );
    harness.http.route(
        &format!("/v1/sessions/{SESSION}/resources/environments/default/changes"),
        json(200, r#"{"entries":[]}"#),
    );
}

fn live_session() -> Harness {
    let mut harness = connected();
    route_session(&harness);
    harness.core.open_session(SESSION.into());
    harness.pump();
    go_live(&mut harness);
    harness
}

fn items_page(frames: &[serde_json::Value]) -> String {
    let mut items: Vec<serde_json::Value> = Vec::new();
    for data in frames {
        let item = match data["type"].as_str() {
            Some("response.output_item.done") => data["item"].clone(),
            Some("session.input.consumed") => {
                let c = &data["data"];
                let mut item = c["data"].clone();
                item["id"] = c["item_id"].clone();
                item["type"] = c["type"].clone();
                item
            }
            _ => continue,
        };
        let key = |v: &serde_json::Value| {
            v.get("call_id")
                .filter(|_| v["type"] == "function_call")
                .cloned()
                .unwrap_or_else(|| v["id"].clone())
        };
        items.retain(|existing| key(existing) != key(&item));
        items.push(item);
    }
    items.reverse();
    serde_json::json!({"object": "list", "data": items, "has_more": false}).to_string()
}

#[test]
fn connect_stream_turn_stall_reconnect_and_unauthorized() {
    let mut harness = connected();
    let events = harness.events.all();
    let p = phases(&events);
    assert!(matches!(p[0], ConnectionPhase::Discovering { .. }));
    assert!(matches!(p[1], ConnectionPhase::Connecting { .. }));
    assert!(matches!(p[2], ConnectionPhase::Connected { ref server } if server.user_id == "local"));
    assert!(events.contains(&CoreEvent::SessionListLoaded));

    // Recorded turn streams chunk-by-chunk and hydrates before SessionHydrated.
    route_session(&harness);
    harness.core.open_session(SESSION.into());
    harness.pump();
    let (sink, handle, req) = harness.streams.last();
    assert!(req.url.ends_with(&format!("/v1/sessions/{SESSION}/stream")));
    sink.response(200, event_stream_head());
    let frames: Vec<(serde_json::Value, String)> =
        fixture("sse/recorded-turn-text-tool-completion.jsonl")
            .lines()
            .filter(|l| !l.trim().is_empty())
            .map(|l| {
                let f: serde_json::Value = serde_json::from_str(l).unwrap();
                (
                    f["data"].clone(),
                    format!("{}\n\n", f["raw"].as_str().unwrap()),
                )
            })
            .collect();
    for (i, (_, raw)) in frames.iter().enumerate() {
        let committed: Vec<_> = frames[..=i].iter().map(|(d, _)| d.clone()).collect();
        harness.http.route(
            &format!("/v1/sessions/{SESSION}/items"),
            json(200, &items_page(&committed)),
        );
        let mid = raw.len() / 2;
        sink.chunk(raw.as_bytes()[..mid].to_vec());
        sink.chunk(raw.as_bytes()[mid..].to_vec());
        harness.pump();
    }
    let all = harness.events.all();
    let hydrated = all
        .iter()
        .position(|e| {
            *e == CoreEvent::SessionHydrated {
                session_id: SESSION.into(),
            }
        })
        .unwrap();
    let before = all[..hydrated]
        .iter()
        .rev()
        .find(|e| !matches!(e, CoreEvent::DecisionsChanged { .. }));
    assert!(matches!(before, Some(CoreEvent::TranscriptChanged { .. })));
    let rows = rows_from(&all, SESSION);
    let visible: Vec<_> = rows.iter().filter(|r| !r.is_activity_only).collect();
    assert_eq!(visible.len(), 4);
    assert_eq!(
        (visible[0].role, visible[3].text.as_str()),
        (RowRole::User, "The command printed fixture-hello.")
    );
    assert_eq!(
        all.iter()
            .filter(|e| matches!(e, CoreEvent::Error { .. }))
            .count(),
        0
    );

    // Stalled stream cancels and reconnects; 401 asks for sign-in.
    harness.advance(45_000);
    assert_eq!(handle.cancels.load(Ordering::SeqCst), 1);
    harness.advance(6_000);
    assert_eq!(harness.streams.count(), 2);
    let (sink2, _, _) = harness.streams.last();
    sink2.response(401, Vec::new());
    sink2.finish(None);
    harness.pump();
    assert!(harness.events.all().iter().any(|e| matches!(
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
fn updates_socket_watch_frames_elicitation_and_foreground() {
    let mut harness = connected();
    let (req, sink, socket) = harness.sockets.last();
    assert!(
        req.url
            .starts_with("ws://127.0.0.1:6767/v1/sessions/updates")
    );
    sink.opened();
    harness.advance(WATCH_COALESCE_MS);
    let watch: serde_json::Value =
        serde_json::from_str(lock(&socket.sent).last().unwrap()).unwrap();
    assert_eq!(
        (
            watch["type"].as_str(),
            watch["session_ids"].as_array().unwrap().len()
        ),
        (Some("watch"), 3)
    );

    harness.events.take();
    sink.message(SocketMessage::Text(
        r#"{"type":"snapshot","items":[{"id":"e4c1ef06c8b844a6bb414db5efe0df7e","status":"running","title":"renamed","created_at":1,"updated_at":2,"permission_level":4}]}"#.into(),
    ));
    sink.message(SocketMessage::Text(
        r#"{"type":"mystery","secret":"x"}"#.into(),
    ));
    harness.pump();
    let events = harness.events.take();
    assert!(events.contains(&CoreEvent::UnknownUpdate {
        frame_type: "mystery".into()
    }));
    assert!(events.contains(&CoreEvent::UpdatesLinkChanged {
        state: LinkState::Live
    }));

    // Elicitation notifies and updates badge; viewing clears badge.
    harness.core.set_notifications_allowed(true);
    harness.pump();
    let mut row = serde_json::json!({"id":"asking","status":"running","title":"asking","created_at":1,"updated_at":2,"permission_level":4});
    sink.message(SocketMessage::Text(
        serde_json::json!({"type":"changed","items":[row.clone()]}).to_string(),
    ));
    harness.pump();
    harness.events.take();
    row["pending_elicitations_count"] = serde_json::json!(1);
    sink.message(SocketMessage::Text(
        serde_json::json!({"type":"changed","items":[row]}).to_string(),
    ));
    harness.pump();
    let ev = harness.events.take();
    assert!(ev.iter().any(|e| matches!(e, CoreEvent::Notification { notification } if notification.kind == NotificationKind::Approval)));
    assert!(ev.iter().any(|e| matches!(e, CoreEvent::BadgeChanged { session_ids } if session_ids == &["asking".to_owned()])));
    harness.core.set_view(Some("asking".into()), true);
    harness.pump();
    assert!(
        harness.events.take().iter().any(
            |e| matches!(e, CoreEvent::BadgeChanged { session_ids } if session_ids.is_empty())
        )
    );

    // Foreground redials disconnected socket and stream immediately.
    route_session(&harness);
    harness.core.open_session(SESSION.into());
    harness.pump();
    go_live(&mut harness);
    let (stream_sink, _, _) = harness.streams.last();
    let offline = ConnectionFailure::Offline {
        message: "gone".into(),
    };
    sink.ended(SocketEnd::Failed {
        failure: offline.clone(),
    });
    stream_sink.finish(Some(offline));
    harness.pump();
    let (sockets, streams) = (harness.sockets.count(), harness.streams.count());
    harness.core.foreground();
    harness.pump();
    assert_eq!(
        (harness.sockets.count(), harness.streams.count()),
        (sockets + 1, streams + 1)
    );
}

#[test]
fn older_history_paging_demo_and_stream_side_effects() {
    let mut harness = connected();
    route_session(&harness);
    let items = format!("/v1/sessions/{SESSION}/items");
    let page = |ids: &[&str], more: bool| {
        let data: Vec<_> = ids
            .iter()
            .map(|id| serde_json::json!({"id": id, "type": "message", "role": "assistant", "content": id}))
            .collect();
        serde_json::json!({"data": data, "has_more": more, "last_id": ids.last()}).to_string()
    };
    harness
        .http
        .route(&items, json(200, &page(&["msg_3", "msg_2"], true)));
    harness.http.route_query(
        &items,
        "after",
        "msg_2",
        json(200, &page(&["msg_1"], false)),
    );
    harness.core.open_session(SESSION.into());
    harness.pump();
    go_live(&mut harness);
    assert_eq!(harness.http.count(&items), 2, "prefetched older page");
    harness
        .http
        .route_query(&items, "after", "msg_2", json(503, "{}"));
    harness.core.load_older_history(SESSION.into());
    harness.pump();
    let ids: Vec<_> = rows_from(&harness.events.all(), SESSION)
        .into_iter()
        .map(|r| r.id)
        .collect();
    assert_eq!(ids, ["msg_1", "msg_2", "msg_3"]);
    harness.core.load_older_history(SESSION.into());
    harness.pump();
    assert_eq!(harness.http.count(&items), 2);

    // Side effects: changed files invalidation, journal append, deduped browser action.
    harness.http.route(
        &format!("/v1/sessions/{SESSION}/resources/environments/default/changes"),
        json(200, r#"{"object":"list","data":[{"path":"src/a.rs","status":"modified"}],"has_more":false}"#),
    );
    harness.events.take();
    let (sink, _, _) = harness.streams.last();
    for frame in [
        format!("event: session.changed_files.invalidated\ndata: {{\"type\":\"session.changed_files.invalidated\",\"session_id\":\"{SESSION}\",\"environment_id\":\"default\"}}\n\n"),
        format!("event: session.journal.appended\ndata: {{\"type\":\"session.journal.appended\",\"conversation_id\":\"{SESSION}\",\"entry\":{{\"id\":\"p1\",\"position\":0,\"created_at\":1795080000,\"scheduled_task_run_id\":null,\"step\":null,\"author\":{{\"type\":\"agent\"}},\"kind\":\"plan\",\"content\":{{\"version\":1,\"name\":\"Ship\",\"steps\":[],\"graph_revision\":\"r1\"}},\"workflow_id\":null}}}}\n\n"),
        "event: browser.action_request\ndata: {\"type\":\"browser.action_request\",\"action_id\":\"baction_1\",\"action\":\"navigate\",\"args\":{\"url\":\"https://example.com\"}}\n\n".into(),
        "event: browser.action_request\ndata: {\"type\":\"browser.action_request\",\"action_id\":\"baction_1\",\"action\":\"navigate\",\"args\":{\"url\":\"https://example.com\"}}\n\n".into(),
    ] {
        sink.chunk(frame.into_bytes());
    }
    harness.pump();
    let ev = harness.events.take();
    assert!(ev.iter().any(|e| matches!(e, CoreEvent::ChangedFiles { update: ChangedFilesUpdate::Loaded(f), .. } if f[0].path == "src/a.rs")));
    assert!(ev.iter().any(|e| matches!(e, CoreEvent::SessionJournalAppended { entry: Some(entry), .. } if entry.id == "p1")));
    assert_eq!(
        ev.iter()
            .filter(|e| matches!(e, CoreEvent::BrowserActionRequested { .. }))
            .count(),
        1
    );

    // Offline demo connects and opens sample transcript.
    let mut demo = Harness::demo();
    assert!(matches!(
        demo.connect_to("").unwrap(),
        ConnectionPhase::Connected { .. }
    ));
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
        let core = lock(&self.core).clone().and_then(|c| c.upgrade());
        if let Some(core) = core {
            core.unsubscribe(self.own_id.load(Ordering::SeqCst));
            core.subscribe(Arc::new(Recorder::default()));
            core.set_view(Some(SESSION.into()), true);
            core.close_session(SESSION.into());
            core.refresh_sessions();
            assert!(core.composer_text(SESSION.into()).is_ok());
            assert!(core.is_send_blocked(SESSION.into()).is_ok());
            core.disconnect();
            *lock(&self.core) = None;
        }
    }
}

#[test]
fn late_callbacks_reentrant_listener_shutdown_and_idle_engine_edges() {
    // Late callback from closed stream cannot touch reopened session.
    let mut harness = live_session();
    let (old_sink, _, _) = harness.streams.last();
    harness.core.close_session(SESSION.into());
    harness.pump();
    harness.core.open_session(SESSION.into());
    harness.pump();
    let (new_sink, new_handle, _) = harness.streams.last();
    new_sink.response(200, event_stream_head());
    new_sink.chunk(HEARTBEAT.to_vec());
    harness.pump();
    harness.events.take();
    old_sink.chunk(HEARTBEAT.to_vec());
    old_sink.finish(Some(ConnectionFailure::Cancelled));
    harness.pump();
    assert_eq!(new_handle.cancels.load(Ordering::SeqCst), 0);
    assert_eq!(
        harness
            .events
            .take()
            .iter()
            .filter(|e| matches!(e, CoreEvent::SessionLinkChanged { .. }))
            .count(),
        0
    );

    // Reentrant listener calling back synchronously does not deadlock.
    let listener = Arc::new(Reentrant {
        core: Mutex::new(Some(Arc::downgrade(&harness.core))),
        own_id: AtomicU64::new(0),
        seen: AtomicUsize::new(0),
    });
    let id = harness.core.subscribe(listener.clone());
    listener.own_id.store(id, Ordering::SeqCst);
    harness.core.refresh_sessions();
    harness.pump();
    assert_eq!(listener.seen.load(Ordering::SeqCst), 1);
    assert_eq!(
        phases(&harness.events.all()).pop(),
        Some(ConnectionPhase::Disconnected)
    );

    // Shutdown cancels active handles and refuses further read marks.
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
    assert!(
        h2.call(|c| async move { c.set_session_unread(SESSION.into(), true).await })
            .is_err()
    );

    // Direct idle engine edges: close cleanup, stale socket attempt, discovery limit, closed history.
    let h3 = Harness::new(UrlPolicy::Development);
    let (mut engine, _rx) = h3.idle_engine();
    engine.open_session("conv_a");
    let (timer, _reg) = AbortHandle::new_pair();
    let fake_handle = Arc::new(FakeHandle::default());
    let driver = engine.drivers.get_mut("conv_a").unwrap();
    driver.timers.insert(99, timer.clone());
    driver.handles.insert(AttemptId(99), fake_handle.clone());
    engine.close_session("conv_a");
    assert!(timer.is_aborted());
    assert_eq!(
        (
            fake_handle.cancels.load(Ordering::SeqCst),
            engine.drivers.len()
        ),
        (1, 0)
    );
    let orphan = Arc::new(FakeHandle::default());
    engine.keep_stream_handle("gone", AttemptId(1), orphan.clone());
    assert_eq!(orphan.cancels.load(Ordering::SeqCst), 1);

    let sock = Arc::new(FakeSocket::default());
    engine.socket = Some(Socket {
        attempt: AttemptId(2),
        handle: Some(sock.clone()),
        outbox: None,
    });
    engine.updates_output(UpdatesOutput::Close {
        attempt: AttemptId(1),
        code: 1000,
        reason: String::new(),
    });
    assert_eq!(lock(&sock.closes).len(), 0);
    engine.updates_output(UpdatesOutput::Close {
        attempt: AttemptId(2),
        code: 1000,
        reason: String::new(),
    });
    assert!(engine.socket.is_none() && lock(&sock.closes).len() == 1);
    h3.events.take();
    engine.updates_output(UpdatesOutput::DiscoveryNotWatched {
        ids: vec!["conv_new".into()],
        error: WatchError::LimitExceeded {
            requested: 501,
            limit: 500,
        },
    });
    assert!(matches!(
        h3.events.take().as_slice(),
        [CoreEvent::Error {
            scope: ErrorScope::SessionList,
            ..
        }]
    ));

    let sync = ConversationSync::create("gone");
    let reading = sync.open_stream_raw();
    let snap = serde_json::json!({"id": "gone", "status": "idle", "created_at": 1});
    sync.finish_hydration_raw(
        &reading,
        &serde_json::from_value(snap).unwrap(),
        &[],
        Some("c1"),
    )
    .unwrap();
    let req = sync.begin_older_history_raw().unwrap();
    engine.older_loaded("gone", &req, Err(SessionError::NotConnected));
    assert_eq!(h3.events.take(), []);
}

#[test]
fn read_driver_marks_background_errors_and_device_persistence() {
    let unread = |events: &[CoreEvent]| -> Vec<Vec<String>> {
        events
            .iter()
            .filter_map(|e| match e {
                CoreEvent::UnreadChanged { session_ids } => Some(session_ids.clone()),
                _ => None,
            })
            .collect()
    };
    let read_state = "/v1/sessions/conv_a/read-state";
    let mut harness = Harness::new(UrlPolicy::Development);
    harness.local_server();
    harness.http.route(
        "/v1/sessions",
        json(200, r#"{"object":"list","data":[{"id":"conv_a","status":"idle","title":"A","created_at":1,"updated_at":100,"permission_level":4,"viewer_last_seen":100}],"has_more":false}"#),
    );
    harness
        .http
        .route_method("PUT", read_state, json(200, r#"{"ok":true}"#));
    harness.connect_to(LOCAL_SERVER).unwrap();
    harness.events.take();
    harness
        .call(|c| async move { c.set_session_unread("conv_a".into(), true).await })
        .unwrap();
    assert_eq!(
        (
            harness.http.count(read_state),
            unread(&harness.events.take())
        ),
        (1, vec![vec!["conv_a".into()]])
    );

    harness
        .http
        .route_method("PUT", read_state, json(500, r#"{"detail":"boom"}"#));
    harness.core.set_view(Some("conv_a".into()), true);
    harness.pump();
    assert_eq!(
        harness
            .events
            .take()
            .iter()
            .filter(|e| matches!(
                e,
                CoreEvent::Error {
                    scope: ErrorScope::Session { .. },
                    ..
                }
            ))
            .count(),
        1
    );

    let folder = TempFolder::new("read-driver-device-marks");
    let launch = || {
        let mut h = Harness::with_cache(&folder.0);
        h.local_server();
        h.http.route(
            "/v1/sessions",
            json(200, r#"{"object":"list","data":[{"id":"conv_a","status":"idle","title":"A","created_at":1,"updated_at":100,"permission_level":4}],"has_more":false}"#),
        );
        h.call(|c| async move {
            c.connect("http://127.0.0.1:6767".into(), Some("local".into()))
                .await
        })
        .unwrap();
        h
    };
    let mut first = launch();
    first
        .call(|c| async move { c.set_session_unread("conv_a".into(), true).await })
        .unwrap();
    first.core.flush_message_cache();
    drop(first);
    let second = launch();
    assert_eq!(unread(&second.events.take()), [["conv_a"]]);
}
