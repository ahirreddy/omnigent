//! Terminal attach through the real core: every state a host can see, and hostile ordering.
#![allow(
    clippy::too_many_lines,
    reason = "one journey per state a host can see"
)]

use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};

use super::*;
use crate::events::CoreEvent;
use crate::host::{ConnectionFailure, SocketEnd, SocketMessage};
use crate::test_support::{Harness, connected, json};

#[derive(Default)]
struct Recorder {
    states: Mutex<Vec<TerminalAttachState>>,
    output: Mutex<Vec<u8>>,
    clipboard: Mutex<Vec<String>>,
    notices: Mutex<Vec<String>>,
    dropped: Mutex<Vec<(u64, TerminalInputDropReason)>>,
    resets: AtomicUsize,
}

impl TerminalAttachListener for Recorder {
    fn on_state(&self, state: TerminalAttachState) {
        crate::engine::lock(&self.states).push(state);
    }
    fn on_output(&self, bytes: Vec<u8>) {
        crate::engine::lock(&self.output).extend(bytes);
    }
    fn on_reset_screen(&self) {
        self.resets.fetch_add(1, Ordering::SeqCst);
    }
    fn on_clipboard_write(&self, text: String) {
        crate::engine::lock(&self.clipboard).push(text);
    }
    fn on_input_dropped(&self, byte_count: u64, reason: TerminalInputDropReason) {
        crate::engine::lock(&self.dropped).push((byte_count, reason));
    }
    fn on_notice(&self, message: String) {
        crate::engine::lock(&self.notices).push(message);
    }
}

impl Recorder {
    fn last(&self) -> TerminalAttachState {
        crate::engine::lock(&self.states).last().cloned().unwrap()
    }
}

/// An attach on a connected harness, started and its socket opened.
fn attached(permission_level: Option<i64>) -> (Harness, Arc<Recorder>, Arc<TerminalAttachDriver>) {
    let mut harness = connected();
    let recorder = Arc::new(Recorder::default());
    let driver = harness.core.terminal_attach(
        "conv_a".into(),
        "terminal_codex_main".into(),
        permission_level,
        None,
        recorder.clone(),
    );
    driver.start();
    harness.pump();
    let (_, sink, _) = harness.sockets.last();
    sink.opened();
    harness.pump();
    (harness, recorder, driver)
}

fn text(body: &serde_json::Value) -> SocketMessage {
    SocketMessage::Text {
        text: body.to_string(),
    }
}

#[test]
fn a_read_only_attach_drops_input_and_says_why() {
    let (mut harness, recorder, driver) = attached(Some(1));
    let (request, _, socket) = harness.sockets.last();
    assert!(request.url.contains("read_only"), "{}", request.url);
    assert_eq!(
        recorder.last(),
        TerminalAttachState::Attached { read_only: true }
    );
    driver.send_input(b"rm -rf".to_vec());
    harness.pump();
    assert_eq!(
        crate::engine::lock(&recorder.dropped).as_slice(),
        &[(6, TerminalInputDropReason::ReadOnly)]
    );
    assert_eq!(crate::engine::lock(&socket.sent_binary).len(), 0);
}

#[test]
fn control_frames_reach_the_listener_and_bad_ones_become_notices() {
    let (mut harness, recorder, _driver) = attached(Some(4));
    let (_, sink, _) = harness.sockets.last();
    sink.message(text(&serde_json::json!({
        "type": "tmux-replies",
        "queries": ["da1"],
    })));
    sink.message(text(&serde_json::json!({
        "type": "clipboard-write",
        "encoding": "base64",
        "data": "aGVsbG8=",
    })));
    harness.pump();
    assert_eq!(
        crate::engine::lock(&recorder.clipboard).as_slice(),
        ["hello"]
    );
    assert_eq!(crate::engine::lock(&recorder.notices).len(), 0);

    sink.message(text(&serde_json::json!({
        "type": "clipboard-write",
        "encoding": "base64",
        "data": "/w==",
    })));
    sink.message(text(&serde_json::json!({"type": "from-the-future"})));
    sink.message(SocketMessage::Text {
        text: "not json".into(),
    });
    harness.pump();
    let notices = crate::engine::lock(&recorder.notices).clone();
    assert_eq!(notices.len(), 3, "{notices:?}");
    assert!(notices[0].contains("not UTF-8"), "{notices:?}");
    assert!(notices[1].contains("from-the-future"), "{notices:?}");
    assert!(notices[2].contains("unreadable"), "{notices:?}");
}

#[test]
fn a_socket_lost_mid_attach_reconnects_clears_the_screen_and_ignores_the_old_socket() {
    let (mut harness, recorder, driver) = attached(Some(4));
    let before = harness.sockets.count();
    let (_, old_sink, old_socket) = harness.sockets.last();
    old_sink.ended(SocketEnd::Failed {
        failure: ConnectionFailure::Offline {
            message: "gone".into(),
        },
    });
    harness.pump();
    assert!(matches!(
        recorder.last(),
        TerminalAttachState::Reconnecting { .. }
    ));
    // Input is never buffered for a later attach.
    driver.send_input(b"x".to_vec());
    harness.pump();
    assert_eq!(
        crate::engine::lock(&recorder.dropped).as_slice(),
        &[(1, TerminalInputDropReason::NotAttached)]
    );
    driver.foreground();
    harness.pump();
    assert_eq!(harness.sockets.count(), before + 1);
    let (_, new_sink, _) = harness.sockets.last();
    new_sink.opened();
    harness.pump();
    assert_eq!(recorder.resets.load(Ordering::SeqCst), 1);

    // The old socket's stragglers: its output, a second end, a second open.
    old_sink.message(SocketMessage::Binary {
        bytes: b"late".to_vec(),
    });
    old_sink.opened();
    old_sink.ended(SocketEnd::Failed {
        failure: ConnectionFailure::Cancelled,
    });
    harness.pump();
    assert_eq!(crate::engine::lock(&recorder.output).len(), 0);
    assert_eq!(
        recorder.last(),
        TerminalAttachState::Attached { read_only: false }
    );
    assert_eq!(crate::engine::lock(&old_socket.closes).len(), 0);
}

#[test]
fn a_reconnect_timer_pending_at_drop_never_dials() {
    let (mut harness, _recorder, driver) = attached(Some(4));
    let before = harness.sockets.count();
    let (_, sink, _) = harness.sockets.last();
    sink.ended(SocketEnd::Failed {
        failure: ConnectionFailure::Offline {
            message: "gone".into(),
        },
    });
    harness.pump();
    assert!(harness.scheduler.pending_timers() > 0);
    assert_eq!(format!("{driver:?}"), "TerminalAttachDriver");
    drop(driver);
    harness.pump();
    harness.advance(120_000);
    assert_eq!(harness.sockets.count(), before);
}

#[test]
fn rest_calls_report_their_typed_errors_and_publish_to_an_open_session() {
    let mut harness = connected();
    let list = "/v1/sessions/conv_a/resources/terminals";
    let delete = "/v1/sessions/conv_a/resources/terminals/terminal_main";
    harness.http.route(list, json(403, r#"{"detail":"no"}"#));
    let core = Arc::clone(&harness.core);
    let error = harness
        .run(async move { core.list_terminals("conv_a".into()).await })
        .unwrap_err();
    assert!(
        matches!(
            error,
            CoreError::Terminal {
                kind: TerminalErrorKind::Forbidden,
                ..
            }
        ),
        "{error:?}"
    );

    harness.http.route_method(
        "POST",
        list,
        json(
            200,
            r#"{"id":"terminal_main","type":"terminal","metadata":{"running":true}}"#,
        ),
    );
    let core = Arc::clone(&harness.core);
    let created = harness
        .run(async move { core.create_terminal("conv_a".into(), "zsh".into()).await })
        .unwrap();
    assert_eq!(created.id, "terminal_main");

    harness
        .http
        .route_method("DELETE", delete, json(200, r#"{"id":"terminal_main"}"#));
    let core = Arc::clone(&harness.core);
    assert!(
        harness
            .run(async move {
                core.delete_terminal("conv_a".into(), "terminal_main".into())
                    .await
            })
            .unwrap()
    );
    harness
        .http
        .route_method("DELETE", delete, json(404, r#"{"detail":"gone"}"#));
    let core = Arc::clone(&harness.core);
    assert!(
        !harness
            .run(async move {
                core.delete_terminal("conv_a".into(), "terminal_main".into())
                    .await
            })
            .unwrap()
    );
}

const TERMINALS: &str = "/v1/sessions/conv_a/resources/terminals";
const TERMINAL_MAIN: &str =
    r#"{"id":"terminal_main","type":"terminal","metadata":{"running":true}}"#;

/// A connected harness with `conv_a` open and hydrated, and its stream's sink.
fn opened_session() -> (Harness, Arc<crate::host::ByteSink>) {
    let mut harness = connected();
    harness.writable_session("conv_a");
    harness.http.route(
        TERMINALS,
        json(
            200,
            &format!(r#"{{"object":"list","data":[{TERMINAL_MAIN}],"has_more":false}}"#),
        ),
    );
    harness.core.open_session("conv_a".into());
    harness.pump();
    let (sink, _, _) = harness.streams.last();
    sink.response(
        200,
        vec![crate::http::HttpHeader {
            name: "Content-Type".into(),
            value: "text/event-stream".into(),
        }],
    );
    sink.chunk(b"event: session.heartbeat\ndata: {\"type\":\"session.heartbeat\"}\n\n".to_vec());
    harness.pump();
    (harness, sink)
}

fn stream_frame(body: &serde_json::Value) -> Vec<u8> {
    format!(
        "event: {}\ndata: {body}\n\n",
        body["type"].as_str().unwrap()
    )
    .into_bytes()
}

/// The badges of the last `TerminalsChanged` in `events`.
fn last_badges(events: &[CoreEvent]) -> Option<Vec<(String, TerminalStatus)>> {
    events.iter().rev().find_map(|event| match event {
        CoreEvent::TerminalsChanged { terminals, .. } => Some(
            terminals
                .iter()
                .map(|row| (row.terminal.id.clone(), row.status))
                .collect(),
        ),
        _ => None,
    })
}

#[test]
fn an_activity_badge_lapses_after_the_last_pulse_and_stops_with_the_session() {
    let (mut harness, sink) = opened_session();
    let core = Arc::clone(&harness.core);
    harness
        .run(async move { core.list_terminals("conv_a".into()).await })
        .unwrap();
    let pulse = stream_frame(&serde_json::json!({
        "type": "session.terminal.activity",
        "terminal_id": "terminal_main",
    }));
    harness.events.take();
    sink.chunk(pulse.clone());
    harness.pump();
    assert_eq!(
        last_badges(&harness.events.take()),
        Some(vec![("terminal_main".to_owned(), TerminalStatus::Active)])
    );

    // A second pulse moves the deadline; the first one's timer must not end the badge.
    harness.advance(1_000);
    sink.chunk(pulse.clone());
    harness.pump();
    harness.events.take();
    harness.advance(1_000);
    assert_eq!(last_badges(&harness.events.take()), None);
    harness.advance(500);
    assert_eq!(
        last_badges(&harness.events.take()),
        Some(vec![("terminal_main".to_owned(), TerminalStatus::Idle)])
    );

    sink.chunk(pulse);
    harness.pump();
    harness.core.close_session("conv_a".into());
    harness.pump();
    harness.events.take();
    harness.advance(10_000);
    assert_eq!(last_badges(&harness.events.take()), None);
}
