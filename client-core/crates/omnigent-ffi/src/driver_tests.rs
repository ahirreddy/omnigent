//! Driver tests: the real core over fake host traits, with manual time.

use std::sync::Arc;
use std::sync::atomic::Ordering;

use crate::connection::UrlPolicy;
use crate::engine::lock;
use crate::errors::CoreError;
use crate::events::{ChangedFilesUpdate, ConnectionPhase, CoreEvent, ErrorScope, LinkState};
use crate::host::{ConnectionFailure, SocketMessage};
use crate::http::HttpHeader;
use crate::sessions::SessionListChange;
use crate::test_support::{Harness, TempFolder, connected, envelope_response, fixture, json};
use crate::transcript::{Row, RowRole, apply_row_ops};

const SESSION: &str = "facbcc05b00f4321b98b1929d217abc5";

/// The rows a store holds after applying every transcript event in order.
fn rows_from(events: &[CoreEvent], session_id: &str) -> Vec<Row> {
    let mut rows = Vec::new();
    for event in events {
        match event {
            CoreEvent::TranscriptReset {
                session_id: id,
                rows: reset,
                ..
            } if id == session_id => rows.clone_from(reset),
            CoreEvent::TranscriptChanged {
                session_id: id,
                change,
                ..
            } if id == session_id => {
                rows = apply_row_ops(rows, change.rows.clone()).unwrap();
            }
            _ => {}
        }
    }
    rows
}

/// The recorded frames, each with its SSE text.
fn recorded_frames(path: &str) -> Vec<(serde_json::Value, String)> {
    fixture(path)
        .lines()
        .filter(|line| !line.trim().is_empty())
        .map(|line| {
            let frame: serde_json::Value = serde_json::from_str(line).unwrap();
            let raw = format!("{}\n\n", frame["raw"].as_str().unwrap());
            (frame["data"].clone(), raw)
        })
        .collect()
}

/// `/items` (newest first) after `frames` were committed: the consumed input and each item's
/// last version (a function call's id changes when it completes, so calls key by `call_id`).
fn items_page(frames: &[serde_json::Value]) -> String {
    let mut items: Vec<serde_json::Value> = Vec::new();
    for data in frames {
        let item = match data["type"].as_str() {
            Some("response.output_item.done") => data["item"].clone(),
            Some("session.input.consumed") => {
                let consumed = &data["data"];
                let mut item = consumed["data"].clone();
                item["id"] = consumed["item_id"].clone();
                item["type"] = consumed["type"].clone();
                item
            }
            _ => continue,
        };
        let key = |value: &serde_json::Value| {
            value
                .get("call_id")
                .filter(|_| value["type"] == "function_call")
                .cloned()
                .unwrap_or_else(|| value["id"].clone())
        };
        items.retain(|existing| key(existing) != key(&item));
        items.push(item);
    }
    items.reverse();
    serde_json::json!({"object": "list", "data": items, "has_more": false}).to_string()
}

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
        json(200, &items_page(&[])),
    );
    harness.http.route(
        &format!("/v1/sessions/{SESSION}/resources/environments/default/changes"),
        json(200, r#"{"entries":[]}"#),
    );
}

fn event_stream_head() -> Vec<HttpHeader> {
    vec![HttpHeader {
        name: "Content-Type".into(),
        value: "text/event-stream".into(),
    }]
}

#[test]
fn connect_reports_phases_and_loads_the_list() {
    let harness = connected();
    let events = harness.events.all();
    let phases: Vec<&ConnectionPhase> = events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::ConnectionChanged { phase } => Some(phase),
            _ => None,
        })
        .collect();
    assert!(matches!(phases[0], ConnectionPhase::Discovering { .. }));
    assert!(matches!(phases[1], ConnectionPhase::Connecting { .. }));
    let ConnectionPhase::Connected { server } = phases[2] else {
        panic!("{phases:?}");
    };
    assert_eq!(server.user_id, "local");
    let reset = events.iter().find_map(|event| match event {
        CoreEvent::SessionListChanged {
            change: SessionListChange::Reset { sessions },
        } => Some(sessions),
        _ => None,
    });
    assert_eq!(reset.map(Vec::len), Some(3));
    assert!(events.contains(&CoreEvent::SessionListLoaded));
}

#[test]
fn a_recorded_turn_streams_into_rows() {
    let mut harness = connected();
    route_session(&harness);
    harness.core.open_session(SESSION.into());
    harness.pump();
    let (sink, _, request) = harness.streams.last();
    assert!(
        request
            .url
            .ends_with(&format!("/v1/sessions/{SESSION}/stream"))
    );
    assert!(
        request
            .headers
            .iter()
            .any(|header| header.name == "Accept" && header.value == "text/event-stream")
    );
    sink.response(200, event_stream_head());
    let frames = recorded_frames("sse/recorded-turn-text-tool-completion.jsonl");
    for (index, (_, raw)) in frames.iter().enumerate() {
        let committed: Vec<serde_json::Value> = frames[..=index]
            .iter()
            .map(|(data, _)| data.clone())
            .collect();
        harness.http.route(
            &format!("/v1/sessions/{SESSION}/items"),
            json(200, &items_page(&committed)),
        );
        let bytes = raw.as_bytes();
        let middle = bytes.len() / 2;
        sink.chunk(bytes[..middle].to_vec());
        sink.chunk(bytes[middle..].to_vec());
        harness.pump();
    }
    let events = harness.events.all();
    let hydrated = events
        .iter()
        .position(|event| {
            *event
                == CoreEvent::SessionHydrated {
                    session_id: SESSION.into(),
                }
        })
        .expect("the session hydrated");
    // The history lands before "hydrated", so an app never shows the session empty in between.
    let before = events[..hydrated]
        .iter()
        .rev()
        .find(|event| !matches!(event, CoreEvent::DecisionsChanged { .. }));
    assert!(
        matches!(before, Some(CoreEvent::TranscriptChanged { .. })),
        "{:#?}",
        &events[hydrated.saturating_sub(3)..=hydrated]
    );
    let rows = rows_from(&events, SESSION);
    assert!(rows.iter().all(|row| !row.is_ephemeral), "{rows:#?}");
    let summary: Vec<(RowRole, &str)> = rows
        .iter()
        .filter(|row| !row.is_activity_only)
        .map(|row| (row.role, row.text.as_str()))
        .collect();
    assert_eq!(summary.len(), 4, "{summary:#?}");
    assert_eq!(summary[0].0, RowRole::User);
    assert!(summary[0].1.contains("echo fixture-hello"));
    assert!(summary[1].1.starts_with("Tool call: sys_os_shell"));
    assert!(summary[2].1.contains("stdout: fixture-hello"));
    assert_eq!(
        summary[3],
        (RowRole::Assistant, "The command printed fixture-hello.")
    );
    let errors: Vec<&CoreEvent> = events
        .iter()
        .filter(|event| matches!(event, CoreEvent::Error { .. }))
        .collect();
    assert!(errors.is_empty(), "{errors:#?}");
    let paths = harness.http.paths();
    assert!(paths.contains(&format!("/v1/sessions/{SESSION}/items")));
}

#[test]
fn a_stalled_stream_is_cancelled_and_reopened() {
    let mut harness = connected();
    route_session(&harness);
    harness.core.open_session(SESSION.into());
    harness.pump();
    let (sink, handle, _) = harness.streams.last();
    sink.response(200, event_stream_head());
    sink.chunk(b"event: session.heartbeat\ndata: {\"type\":\"session.heartbeat\"}\n\n".to_vec());
    harness.pump();
    assert_eq!(harness.streams.count(), 1);
    harness.advance(45_000);
    assert_eq!(handle.cancels.load(Ordering::SeqCst), 1);
    harness.advance(6_000);
    assert_eq!(harness.streams.count(), 2, "the stream reconnects");
    let states: Vec<LinkState> = harness
        .events
        .all()
        .into_iter()
        .filter_map(|event| match event {
            CoreEvent::SessionLinkChanged { state, .. } => Some(state),
            _ => None,
        })
        .collect();
    assert!(states.iter().any(|state| matches!(
        state,
        LinkState::Reconnecting {
            reason: CoreError::Link { .. },
            ..
        }
    )));
}

#[test]
fn an_unauthorized_stream_asks_for_sign_in() {
    let mut harness = connected();
    route_session(&harness);
    harness.core.open_session(SESSION.into());
    harness.pump();
    let (sink, _, _) = harness.streams.last();
    sink.response(401, Vec::new());
    sink.finish(None);
    harness.pump();
    let events = harness.events.all();
    assert!(events.iter().any(|event| matches!(
        event,
        CoreEvent::SessionLinkChanged {
            state: LinkState::Failed { .. },
            ..
        }
    )));
    assert!(events.iter().any(|event| matches!(
        event,
        CoreEvent::ConnectionChanged {
            phase: ConnectionPhase::SignInRequired {
                reason: Some(_),
                ..
            }
        }
    )));
}

#[test]
fn the_updates_socket_watches_sessions_and_applies_frames() {
    let mut harness = connected();
    let (request, sink, socket) = harness.sockets.last();
    assert!(
        request
            .url
            .starts_with("ws://127.0.0.1:6767/v1/sessions/updates")
    );
    sink.opened();
    // The first page's rows join the watch a moment after it lands.
    harness.advance(crate::engine::WATCH_COALESCE_MS);
    let sent = lock(&socket.sent).clone();
    let watch: serde_json::Value = serde_json::from_str(sent.last().unwrap()).unwrap();
    assert_eq!(watch["type"], "watch");
    assert_eq!(watch["session_ids"].as_array().unwrap().len(), 3);
    harness.events.take();
    let row = r#"{"id":"e4c1ef06c8b844a6bb414db5efe0df7e","status":"running","title":"renamed","created_at":1,"updated_at":2,"permission_level":4}"#;
    sink.message(SocketMessage::Text {
        text: format!(r#"{{"type":"snapshot","items":[{row}]}}"#),
    });
    sink.message(SocketMessage::Text {
        text: r#"{"type":"mystery","secret":"x"}"#.into(),
    });
    harness.pump();
    let events = harness.events.take();
    let upsert = events.iter().find_map(|event| match event {
        CoreEvent::SessionListChanged {
            change: SessionListChange::Upsert { sessions },
        } => Some(sessions),
        _ => None,
    });
    assert_eq!(upsert.unwrap()[0].title, "renamed");
    assert!(events.contains(&CoreEvent::UnknownUpdate {
        frame_type: "mystery".into()
    }));
    assert!(events.contains(&CoreEvent::UpdatesLinkChanged {
        state: LinkState::Live
    }));
}

#[test]
fn the_demo_connects_offline_and_lists_samples() {
    let mut harness = Harness::demo();
    let core = Arc::clone(&harness.core);
    let phase = harness
        .run(async move { core.connect(String::new(), None).await })
        .unwrap();
    assert!(matches!(phase, ConnectionPhase::Connected { .. }));
    let events = harness.events.all();
    let sessions = events
        .iter()
        .find_map(|event| match event {
            CoreEvent::SessionListChanged {
                change: SessionListChange::Reset { sessions },
            } => Some(sessions.clone()),
            _ => None,
        })
        .unwrap();
    assert_ne!(sessions.len(), 0);
    let id = sessions[0].id.clone();
    harness.core.open_session(id.clone());
    harness.pump();
    assert_ne!(rows_from(&harness.events.all(), &id).len(), 0);
}

/// A newest-first `/items` page of assistant messages.
fn message_page(ids: &[&str], has_more: bool) -> String {
    let data: Vec<serde_json::Value> = ids
        .iter()
        .map(|id| serde_json::json!({"id": id, "type": "message", "role": "assistant", "content": id}))
        .collect();
    serde_json::json!({"data": data, "has_more": has_more, "last_id": ids.last()}).to_string()
}

fn paging_events(events: &[CoreEvent]) -> Vec<(bool, bool)> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::HistoryPagingChanged {
                has_older,
                is_loading,
                ..
            } => Some((*has_older, *is_loading)),
            _ => None,
        })
        .collect()
}

fn row_ids(harness: &Harness) -> Vec<String> {
    rows_from(&harness.events.all(), SESSION)
        .into_iter()
        .map(|row| row.id)
        .collect()
}

#[test]
fn older_history_loads_above_the_rows_on_request() {
    let mut harness = connected();
    route_session(&harness);
    let items = format!("/v1/sessions/{SESSION}/items");
    harness
        .http
        .route(&items, json(200, &message_page(&["msg_3", "msg_2"], true)));
    harness.http.route_query(
        &items,
        "after",
        "msg_2",
        json(200, &message_page(&["msg_1"], false)),
    );
    harness.core.open_session(SESSION.into());
    harness.pump();
    let (sink, _, _) = harness.streams.last();
    sink.response(200, event_stream_head());
    sink.chunk(b"event: session.heartbeat\ndata: {\"type\":\"session.heartbeat\"}\n\n".to_vec());
    harness.pump();
    assert_eq!(row_ids(&harness), ["msg_2", "msg_3"]);
    assert_eq!(
        paging_events(&harness.events.all()),
        [(false, false), (true, false)]
    );

    assert_eq!(
        harness.http.count(&items),
        2,
        "older page decoded before scrolling"
    );
    harness
        .http
        .route_query(&items, "after", "msg_2", json(503, "{}"));
    harness.core.load_older_history(SESSION.into());
    harness.pump();
    assert_eq!(row_ids(&harness), ["msg_1", "msg_2", "msg_3"]);
    assert_eq!(
        paging_events(&harness.events.all()),
        [(false, false), (true, false), (true, true), (false, false)]
    );
    assert_eq!(harness.http.count(&items), 2);
    let older = lock(&harness.http.requests)
        .iter()
        .find(|r| r.url.contains("after=msg_2"))
        .cloned()
        .unwrap();
    assert!(older.url.contains("after=msg_2"), "{}", older.url);
    // Nothing older is left to ask for.
    harness.core.load_older_history(SESSION.into());
    harness.pump();
    assert_eq!(harness.http.count(&items), 2);
}

const HEARTBEAT: &[u8] = b"event: session.heartbeat\ndata: {\"type\":\"session.heartbeat\"}\n\n";

/// A connected harness with `SESSION` open and its stream live and hydrated.
fn live_session() -> Harness {
    let mut harness = connected();
    route_session(&harness);
    harness.core.open_session(SESSION.into());
    harness.pump();
    let (sink, _, _) = harness.streams.last();
    sink.response(200, event_stream_head());
    sink.chunk(HEARTBEAT.to_vec());
    harness.pump();
    harness
}

fn link_states(events: &[CoreEvent]) -> Vec<LinkState> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::SessionLinkChanged { state, .. } => Some(state.clone()),
            _ => None,
        })
        .collect()
}

fn session_errors(events: &[CoreEvent]) -> Vec<CoreError> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::Error {
                scope: ErrorScope::Session { .. },
                error,
            } => Some(error.clone()),
            _ => None,
        })
        .collect()
}

/// `URLSession` reports a cancelled task after the cancel: closing a tab and reopening it must not
/// let the old task's end kill the new stream.
#[test]
fn a_late_callback_from_a_closed_stream_cannot_touch_the_reopened_session() {
    let mut harness = live_session();
    let (old_sink, _, _) = harness.streams.last();
    harness.core.close_session(SESSION.into());
    harness.pump();
    harness.core.open_session(SESSION.into());
    harness.pump();
    assert_eq!(harness.streams.count(), 2);
    let (new_sink, new_handle, _) = harness.streams.last();
    new_sink.response(200, event_stream_head());
    new_sink.chunk(HEARTBEAT.to_vec());
    harness.pump();
    harness.events.take();

    old_sink.chunk(HEARTBEAT.to_vec());
    old_sink.response(200, event_stream_head());
    old_sink.finish(Some(ConnectionFailure::Cancelled));
    harness.pump();
    let events = harness.events.take();
    assert_eq!(link_states(&events), [], "{events:#?}");
    assert_eq!(new_handle.cancels.load(Ordering::SeqCst), 0);
    assert_eq!(harness.streams.count(), 2);
}

/// The updates socket of a connected harness, opened and live.
fn live_socket(
    harness: &mut Harness,
) -> (
    Arc<crate::host::MessageSink>,
    Arc<crate::test_support::FakeSocket>,
) {
    let (_, sink, socket) = harness.sockets.last();
    sink.opened();
    sink.message(SocketMessage::Text {
        text: r#"{"type":"snapshot","items":[]}"#.into(),
    });
    harness.pump();
    (sink, socket)
}

fn frame(harness: &mut Harness, sink: &crate::host::MessageSink, text: &serde_json::Value) {
    sink.message(SocketMessage::Text {
        text: text.to_string(),
    });
    harness.pump();
}

fn session_row(id: &str, status: &str, updated_at: i64) -> serde_json::Value {
    serde_json::json!({
        "id": id,
        "status": status,
        "title": id,
        "created_at": 1,
        "updated_at": updated_at,
        "permission_level": 4,
    })
}

#[test]
fn a_foreground_during_a_reconnect_wait_reconnects_now() {
    let mut harness = live_session();
    let (socket_sink, _) = live_socket(&mut harness);
    let (stream_sink, _, _) = harness.streams.last();
    socket_sink.ended(crate::host::SocketEnd::Failed {
        failure: ConnectionFailure::Offline {
            message: "gone".into(),
        },
    });
    stream_sink.finish(Some(ConnectionFailure::Offline {
        message: "gone".into(),
    }));
    harness.pump();
    let sockets = harness.sockets.count();
    let streams = harness.streams.count();
    harness.core.foreground();
    harness.pump();
    assert_eq!(
        harness.sockets.count(),
        sockets + 1,
        "the socket redials at once"
    );
    assert_eq!(
        harness.streams.count(),
        streams + 1,
        "the stream reopens at once"
    );
}

/// A listener that calls back into the core from inside `on_event`.
struct Reentrant {
    core: std::sync::Mutex<Option<std::sync::Weak<crate::client::ClientCore>>>,
    own_id: std::sync::atomic::AtomicU64,
    seen: std::sync::atomic::AtomicUsize,
}

impl crate::events::CoreListener for Reentrant {
    fn on_event(&self, _event: CoreEvent) {
        self.seen.fetch_add(1, Ordering::SeqCst);
        let core = lock(&self.core).clone().and_then(|core| core.upgrade());
        if let Some(core) = core {
            // Every synchronous call a host could make from a callback.
            core.unsubscribe(self.own_id.load(Ordering::SeqCst));
            core.subscribe(Arc::new(crate::test_support::Recorder::default()));
            core.set_view(Some(SESSION.into()), true);
            core.close_session(SESSION.into());
            core.refresh_sessions();
            // Each of these answers an error or a value without waiting on the engine.
            assert!(core.composer_text(SESSION.into()).is_ok());
            assert!(core.is_send_blocked(SESSION.into()).is_ok());
            core.disconnect();
            *lock(&self.core) = None;
        }
    }
}

#[test]
fn a_listener_may_call_back_into_the_core_during_delivery() {
    let mut harness = live_session();
    let listener = Arc::new(Reentrant {
        core: std::sync::Mutex::new(Some(Arc::downgrade(&harness.core))),
        own_id: std::sync::atomic::AtomicU64::new(0),
        seen: std::sync::atomic::AtomicUsize::new(0),
    });
    let id = harness.core.subscribe(listener.clone());
    listener.own_id.store(id, Ordering::SeqCst);
    harness.core.refresh_sessions();
    harness.pump();
    assert_eq!(
        listener.seen.load(Ordering::SeqCst),
        1,
        "it left on the first event"
    );
    let last = crate::test_support::phases(&harness.events.all()).pop();
    assert_eq!(last, Some(ConnectionPhase::Disconnected));
}

#[test]
fn shutting_down_stops_the_engine_and_every_stream() {
    let mut harness = live_session();
    let (_, handle, _) = harness.streams.last();
    let (_, _, socket) = harness.sockets.last();
    harness.core.shutdown();
    harness.pump();
    assert_eq!(handle.cancels.load(Ordering::SeqCst), 1);
    assert_eq!(lock(&socket.closes).len(), 1);
    // A second shutdown, or anything else, reaches no engine.
    harness.events.take();
    harness.core.shutdown();
    harness.core.refresh_sessions();
    harness.pump();
    assert_eq!(harness.events.take(), []);
    let core = Arc::clone(&harness.core);
    let result = harness.run(async move { core.mark_session_seen(SESSION.into()).await });
    assert!(
        matches!(result, Err(CoreError::Session { .. })),
        "{result:?}"
    );
    let core = Arc::clone(&harness.core);
    let result = harness.run(async move { core.set_session_unread(SESSION.into(), true).await });
    assert!(
        matches!(result, Err(CoreError::Session { .. })),
        "{result:?}"
    );
}

#[test]
fn an_elicitation_notifies_at_once_and_the_badge_follows() {
    let mut harness = connected();
    let (sink, _) = live_socket(&mut harness);
    harness.core.set_notifications_allowed(true);
    harness.pump();
    let mut row = session_row("asking", "running", 2);
    frame(
        &mut harness,
        &sink,
        &serde_json::json!({"type": "changed", "items": [row.clone()]}),
    );
    harness.events.take();
    row["pending_elicitations_count"] = serde_json::json!(1);
    frame(
        &mut harness,
        &sink,
        &serde_json::json!({"type": "changed", "items": [row.clone()]}),
    );
    let events = harness.events.take();
    assert!(
        events.iter().any(|event| matches!(
            event,
            CoreEvent::Notification { notification }
                if notification.kind == crate::events::NotificationKind::Approval
        )),
        "{events:#?}"
    );
    assert!(
        events.iter().any(|event| matches!(
            event,
            CoreEvent::BadgeChanged { session_ids } if session_ids == &["asking".to_owned()]
        )),
        "{events:#?}"
    );
    // Looking at it clears the badge.
    harness.core.set_view(Some("asking".into()), true);
    harness.pump();
    assert!(harness.events.take().iter().any(|event| matches!(
        event,
        CoreEvent::BadgeChanged { session_ids } if session_ids.is_empty()
    )));
}

#[test]
fn stream_side_effects_publish_changed_files_journal_and_deduplicated_browser_actions() {
    let mut harness = live_session();
    harness.http.route(
        &format!("/v1/sessions/{SESSION}/resources/environments/default/changes"),
        json(
            200,
            r#"{"object":"list","data":[{"path":"src/a.rs","status":"modified"}],"has_more":false}"#,
        ),
    );
    harness.events.take();
    let (sink, _, _) = harness.streams.last();
    let changed = format!(
        "event: session.changed_files.invalidated\ndata: {{\"type\":\"session.changed_files.invalidated\",\"session_id\":\"{SESSION}\",\"environment_id\":\"default\"}}\n\n"
    );
    let journal = format!(
        "event: session.journal.appended\ndata: {{\"type\":\"session.journal.appended\",\"conversation_id\":\"{SESSION}\",\"entry\":{{\"id\":\"p1\",\"position\":0,\"created_at\":1795080000,\"scheduled_task_run_id\":null,\"step\":null,\"author\":{{\"type\":\"agent\"}},\"kind\":\"plan\",\"content\":{{\"version\":1,\"name\":\"Ship\",\"steps\":[],\"graph_revision\":\"r1\"}},\"workflow_id\":null}}}}\n\n"
    );
    let action = "event: browser.action_request\ndata: {\"type\":\"browser.action_request\",\"action_id\":\"baction_1\",\"action\":\"navigate\",\"args\":{\"url\":\"https://example.com\"}}\n\n";
    sink.chunk(changed.into_bytes());
    sink.chunk(journal.into_bytes());
    sink.chunk(action.as_bytes().to_vec());
    sink.chunk(action.as_bytes().to_vec());
    harness.pump();

    let events = harness.events.take();
    assert!(events.iter().any(|event| matches!(
        event,
        CoreEvent::ChangedFiles {
            session_id,
            environment_id,
            update: ChangedFilesUpdate::Loaded { files },
        } if session_id == SESSION && environment_id == "default" && files[0].path == "src/a.rs"
    )));
    assert!(events.iter().any(|event| matches!(
        event,
        CoreEvent::SessionJournalAppended {
            session_id,
            entry: Some(entry),
        } if session_id == SESSION && entry.id == "p1"
    )));
    let browser_actions: Vec<_> = events
        .iter()
        .filter(|event| matches!(event, CoreEvent::BrowserActionRequested { .. }))
        .collect();
    assert_eq!(browser_actions.len(), 1, "{browser_actions:#?}");
}

#[test]
fn read_driver_writes_marks_reports_background_write_errors_and_persists_device_marks() {
    let unread = |events: &[CoreEvent]| -> Vec<Vec<String>> {
        events
            .iter()
            .filter_map(|event| match event {
                CoreEvent::UnreadChanged { session_ids } => Some(session_ids.clone()),
                _ => None,
            })
            .collect()
    };
    let read_state = "/v1/sessions/conv_a/read-state";
    let tracked_row = r#"{"id":"conv_a","status":"idle","title":"A","created_at":1,"updated_at":100,"permission_level":4,"viewer_last_seen":100}"#;

    let mut harness = Harness::new(UrlPolicy::Development);
    harness.local_server();
    harness.http.route(
        "/v1/sessions",
        json(
            200,
            &format!(r#"{{"object":"list","data":[{tracked_row}],"has_more":false}}"#),
        ),
    );
    harness
        .http
        .route_method("PUT", read_state, json(200, r#"{"ok":true}"#));
    harness
        .call(|core| async move { core.connect("http://127.0.0.1:6767".into(), None).await })
        .unwrap();
    harness.events.take();
    harness
        .call(|core| async move { core.set_session_unread("conv_a".into(), true).await })
        .unwrap();
    assert_eq!(harness.http.count(read_state), 1);
    assert_eq!(unread(&harness.events.take()), [["conv_a"]]);

    // A refused background mark-seen write from `set_view` reports on the session scope.
    harness
        .http
        .route_method("PUT", read_state, json(500, r#"{"detail":"boom"}"#));
    harness.core.set_view(Some("conv_a".into()), true);
    harness.pump();
    assert_eq!(session_errors(&harness.events.take()).len(), 1);

    // Device-local marks survive relaunch for servers without server-side read state.
    let folder = TempFolder::new("read-driver-device-marks");
    let legacy_row = r#"{"id":"conv_a","status":"idle","title":"A","created_at":1,"updated_at":100,"permission_level":4}"#;
    let launch = || {
        let mut harness = Harness::with_cache(&folder.0);
        harness.local_server();
        harness.http.route(
            "/v1/sessions",
            json(
                200,
                &format!(r#"{{"object":"list","data":[{legacy_row}],"has_more":false}}"#),
            ),
        );
        harness
            .call(|core| async move {
                core.connect("http://127.0.0.1:6767".into(), Some("local".into()))
                    .await
            })
            .unwrap();
        harness
    };
    let mut first = launch();
    first
        .call(|core| async move { core.set_session_unread("conv_a".into(), true).await })
        .unwrap();
    first.core.flush_message_cache();
    drop(first);

    let second = launch();
    assert_eq!(unread(&second.events.take()), [["conv_a"]]);
}
