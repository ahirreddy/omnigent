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
use crate::host::{SocketEnd, SocketMessage};
use crate::test_support::{Harness, connected, json, offline_failure};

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
    fn on_state(&self, s: TerminalAttachState) {
        lock(&self.states).push(s);
    }
    fn on_output(&self, b: Vec<u8>) {
        lock(&self.output).extend(b);
    }
    fn on_reset_screen(&self) {
        self.resets.fetch_add(1, Ordering::SeqCst);
    }
    fn on_clipboard_write(&self, t: String) {
        lock(&self.clipboard).push(t);
    }
    fn on_input_dropped(&self, n: u64, r: TerminalInputDropReason) {
        lock(&self.dropped).push((n, r));
    }
    fn on_notice(&self, m: String) {
        lock(&self.notices).push(m);
    }
}
impl Recorder {
    fn last(&self) -> TerminalAttachState {
        lock(&self.states).last().cloned().unwrap()
    }
}

fn attached(perm: Option<i64>) -> (Harness, Arc<Recorder>, Arc<TerminalAttachDriver>) {
    let mut h = connected();
    let rec = Arc::new(Recorder::default());
    let drv = h.core.terminal_attach(
        "conv_a".into(),
        "terminal_codex_main".into(),
        perm,
        None,
        rec.clone(),
    );
    drv.start();
    h.pump();
    h.sockets.last().1.opened();
    h.pump();
    (h, rec, drv)
}

#[test]
fn attach_read_only_control_frames_reconnect_and_drop() {
    let (mut ro_h, ro_rec, ro_drv) = attached(Some(1));
    ro_drv.send_input(b"rm -rf".to_vec());
    ro_h.pump();
    assert_eq!(
        lock(&ro_rec.dropped).as_slice(),
        &[(6, TerminalInputDropReason::ReadOnly)]
    );
    assert!(lock(&ro_h.sockets.last().2.sent_binary).is_empty());

    let (mut h, rec, drv) = attached(Some(4));
    let (_, sink, _) = h.sockets.last();
    for text in [
        r#"{"type":"clipboard-write","encoding":"base64","data":"aGVsbG8="}"#,
        r#"{"type":"from-the-future"}"#,
    ] {
        sink.message(SocketMessage::Text(text.into()));
    }
    h.pump();
    assert_eq!(
        (lock(&rec.clipboard).as_slice(), lock(&rec.notices).len()),
        (&["hello".to_owned()][..], 1)
    );

    let before = h.sockets.count();
    sink.ended(SocketEnd::Failed {
        failure: offline_failure(),
    });
    h.pump();
    assert!(matches!(
        rec.last(),
        TerminalAttachState::Reconnecting { .. }
    ));
    drv.foreground();
    h.pump();
    assert_eq!(h.sockets.count(), before + 1);
    let (_, sink2, _) = h.sockets.last();
    sink2.opened();
    h.pump();
    assert_eq!(rec.resets.load(Ordering::SeqCst), 1);
    sink.message(SocketMessage::Binary(b"late".to_vec()));
    h.pump();
    assert!(lock(&rec.output).is_empty());

    let before_drop = h.sockets.count();
    sink2.ended(SocketEnd::Failed {
        failure: offline_failure(),
    });
    h.pump();
    drop(drv);
    h.pump();
    h.advance(120_000);
    assert_eq!(h.sockets.count(), before_drop);
}

#[test]
fn rest_calls_and_activity_badge_lifecycle() {
    let mut h = connected();
    let list = "/v1/sessions/conv_a/resources/terminals";
    let term = r#"{"id":"terminal_main","type":"terminal","metadata":{"running":true}}"#;
    h.http.route(list, json(403, r#"{"detail":"no"}"#));
    assert!(matches!(
        h.call(|c| async move { c.list_terminals("conv_a".into()).await })
            .unwrap_err(),
        CoreError::Terminal {
            kind: TerminalErrorKind::Forbidden,
            ..
        }
    ));
    h.http.route_method("POST", list, json(200, term));
    assert_eq!(
        h.call(|c| async move { c.create_terminal("conv_a".into(), "zsh".into()).await })
            .unwrap()
            .id,
        "terminal_main"
    );
    h.http.route_method(
        "DELETE",
        "/v1/sessions/conv_a/resources/terminals/terminal_main",
        json(404, r#"{"detail":"gone"}"#),
    );
    assert!(
        !h.call(|c| async move {
            c.delete_terminal("conv_a".into(), "terminal_main".into())
                .await
        })
        .unwrap()
    );

    h.writable_session("conv_a");
    h.http.route(
        list,
        json(
            200,
            &format!(r#"{{"object":"list","data":[{term}],"has_more":false}}"#),
        ),
    );
    h.open_live("conv_a");
    let (sink, _, _) = h.streams.last();
    h.call(|c| async move { c.list_terminals("conv_a".into()).await })
        .unwrap();
    let badges = |ev: &[CoreEvent]| -> Option<Vec<(String, TerminalStatus)>> {
        ev.iter().rev().find_map(|e| match e {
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
    h.advance(1_500);
    assert_eq!(
        badges(&h.events.take()),
        Some(vec![("terminal_main".into(), TerminalStatus::Idle)])
    );
}
