//! Terminal attach driver, REST calls, and activity-badge lifecycle tests.

#![allow(
    clippy::too_many_lines,
    reason = "each test walks one terminal attach or badge lifecycle end to end"
)]

use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};

use super::*;
use crate::engine::lock;
use crate::events::CoreEvent;
use crate::host::{ConnectionFailure, SocketEnd, SocketMessage};
use crate::test_support::{Harness, connected, go_live, json};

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
        lock(&self.states).push(state);
    }
    fn on_output(&self, bytes: Vec<u8>) {
        lock(&self.output).extend(bytes);
    }
    fn on_reset_screen(&self) {
        self.resets.fetch_add(1, Ordering::SeqCst);
    }
    fn on_clipboard_write(&self, text: String) {
        lock(&self.clipboard).push(text);
    }
    fn on_input_dropped(&self, byte_count: u64, reason: TerminalInputDropReason) {
        lock(&self.dropped).push((byte_count, reason));
    }
    fn on_notice(&self, message: String) {
        lock(&self.notices).push(message);
    }
}

impl Recorder {
    fn last(&self) -> TerminalAttachState {
        lock(&self.states).last().cloned().unwrap()
    }
}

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

#[test]
fn attach_read_only_control_frames_reconnect_and_drop_cleanup() {
    // Read-only attach drops input without sending binary frames.
    let (mut ro_h, ro_rec, ro_drv) = attached(Some(1));
    let (req, _, ro_sock) = ro_h.sockets.last();
    assert!(req.url.contains("read_only"));
    assert_eq!(
        ro_rec.last(),
        TerminalAttachState::Attached { read_only: true }
    );
    ro_drv.send_input(b"rm -rf".to_vec());
    ro_h.pump();
    assert_eq!(
        lock(&ro_rec.dropped).as_slice(),
        &[(6, TerminalInputDropReason::ReadOnly)]
    );
    assert_eq!(lock(&ro_sock.sent_binary).len(), 0);

    // Control frames reach listener; bad frames become notices.
    let (mut h, rec, drv) = attached(Some(4));
    let (_, sink, old_sock) = h.sockets.last();
    for text in [
        r#"{"type":"tmux-replies","queries":["da1"]}"#,
        r#"{"type":"clipboard-write","encoding":"base64","data":"aGVsbG8="}"#,
        r#"{"type":"clipboard-write","encoding":"base64","data":"/w=="}"#,
        r#"{"type":"from-the-future"}"#,
        "not json",
    ] {
        sink.message(SocketMessage::Text(text.into()));
    }
    h.pump();
    assert_eq!(lock(&rec.clipboard).as_slice(), ["hello"]);
    let notices = lock(&rec.notices).clone();
    assert_eq!(notices.len(), 3);
    assert!(
        notices[0].contains("not UTF-8")
            && notices[1].contains("from-the-future")
            && notices[2].contains("unreadable")
    );

    // Lost socket drops unattached input, reconnects on foreground with screen reset, ignores stragglers.
    let before = h.sockets.count();
    sink.ended(SocketEnd::Failed {
        failure: ConnectionFailure::Offline {
            message: "gone".into(),
        },
    });
    h.pump();
    assert!(matches!(
        rec.last(),
        TerminalAttachState::Reconnecting { .. }
    ));
    drv.send_input(b"x".to_vec());
    h.pump();
    assert_eq!(
        lock(&rec.dropped).as_slice(),
        &[(1, TerminalInputDropReason::NotAttached)]
    );
    drv.foreground();
    h.pump();
    assert_eq!(h.sockets.count(), before + 1);
    let (_, sink2, _) = h.sockets.last();
    sink2.opened();
    h.pump();
    assert_eq!(rec.resets.load(Ordering::SeqCst), 1);
    sink.message(SocketMessage::Binary(b"late".to_vec()));
    sink.ended(SocketEnd::Failed {
        failure: ConnectionFailure::Cancelled,
    });
    h.pump();
    assert_eq!(
        (lock(&rec.output).len(), lock(&old_sock.closes).len()),
        (0, 0)
    );

    // Pending reconnect timer is cancelled when driver is dropped.
    let before_drop = h.sockets.count();
    sink2.ended(SocketEnd::Failed {
        failure: ConnectionFailure::Offline {
            message: "gone".into(),
        },
    });
    h.pump();
    assert!(h.scheduler.pending_timers() > 0);
    assert_eq!(format!("{drv:?}"), "TerminalAttachDriver");
    drop(drv);
    h.pump();
    h.advance(120_000);
    assert_eq!(h.sockets.count(), before_drop);
}

#[test]
fn rest_calls_and_activity_badge_lapse_and_close() {
    let mut h = connected();
    let list = "/v1/sessions/conv_a/resources/terminals";
    let delete = "/v1/sessions/conv_a/resources/terminals/terminal_main";
    h.http.route(list, json(403, r#"{"detail":"no"}"#));
    assert!(matches!(
        h.call(|c| async move { c.list_terminals("conv_a".into()).await })
            .unwrap_err(),
        CoreError::Terminal {
            kind: TerminalErrorKind::Forbidden,
            ..
        }
    ));
    let term = r#"{"id":"terminal_main","type":"terminal","metadata":{"running":true}}"#;
    h.http.route_method("POST", list, json(200, term));
    assert_eq!(
        h.call(|c| async move { c.create_terminal("conv_a".into(), "zsh".into()).await })
            .unwrap()
            .id,
        "terminal_main"
    );
    h.http
        .route_method("DELETE", delete, json(200, r#"{"id":"terminal_main"}"#));
    assert!(
        h.call(|c| async move {
            c.delete_terminal("conv_a".into(), "terminal_main".into())
                .await
        })
        .unwrap()
    );
    h.http
        .route_method("DELETE", delete, json(404, r#"{"detail":"gone"}"#));
    assert!(
        !h.call(|c| async move {
            c.delete_terminal("conv_a".into(), "terminal_main".into())
                .await
        })
        .unwrap()
    );

    // Activity badge resets deadline on repeated pulses and stops when session closes.
    h.writable_session("conv_a");
    h.http.route(
        list,
        json(
            200,
            &format!(r#"{{"object":"list","data":[{term}],"has_more":false}}"#),
        ),
    );
    h.core.open_session("conv_a".into());
    h.pump();
    go_live(&mut h);
    let (sink, _, _) = h.streams.last();
    h.call(|c| async move { c.list_terminals("conv_a".into()).await })
        .unwrap();
    let badges = |events: &[CoreEvent]| -> Option<Vec<(String, TerminalStatus)>> {
        events.iter().rev().find_map(|e| match e {
            CoreEvent::TerminalsChanged { terminals, .. } => Some(
                terminals
                    .iter()
                    .map(|t| (t.terminal.id.clone(), t.status))
                    .collect(),
            ),
            _ => None,
        })
    };
    let pulse = b"event: session.terminal.activity\ndata: {\"type\":\"session.terminal.activity\",\"terminal_id\":\"terminal_main\"}\n\n";
    h.events.take();
    sink.chunk(pulse.to_vec());
    h.pump();
    assert_eq!(
        badges(&h.events.take()),
        Some(vec![("terminal_main".into(), TerminalStatus::Active)])
    );
    h.advance(1_000);
    sink.chunk(pulse.to_vec());
    h.pump();
    h.events.take();
    h.advance(1_000);
    assert_eq!(badges(&h.events.take()), None);
    h.advance(500);
    assert_eq!(
        badges(&h.events.take()),
        Some(vec![("terminal_main".into(), TerminalStatus::Idle)])
    );
    sink.chunk(pulse.to_vec());
    h.pump();
    h.core.close_session("conv_a".into());
    h.pump();
    h.events.take();
    h.advance(10_000);
    assert_eq!(badges(&h.events.take()), None);
}
