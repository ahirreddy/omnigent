//! Remote browser attach driver, sandbox chrome, REST errors, reconnects, and notice wording tests.

#![allow(
    clippy::too_many_lines,
    reason = "end-to-end browser attach and reconnect journeys check protocol ordering"
)]

use std::sync::{Arc, Mutex};

use futures::future::AbortHandle;
use omnigent_core::realtime::AttemptId;
use omnigent_core::remote_browser::{AttachOutput, Notice};
use omnigent_protocol::remote_browser::HostError;

use crate::engine::lock;
use crate::errors::CoreError;
use crate::host::{
    ConnectionFailure, MessageSink, SocketEnd, SocketMessage, TransportError, WebSocketHandle,
};
use crate::remote_browser::driver::{Msg, describe, idle_loop};
use crate::remote_browser::{
    ChromeBrowserAction, ChromeBrowserFrame, ControlHolder, KeyInput, KeyKind, MouseButton,
    MouseInput, MouseKind, RemoteBrowserAgentActivity, RemoteBrowserClosedReason,
    RemoteBrowserConnection, RemoteBrowserErrorKind, RemoteBrowserListener, RemoteBrowserMode,
    RemoteBrowserNotice, RemoteBrowserSnapshot, RemoteEditOp, RemoteTabClosedReason,
    RemoteViewport, SandboxChromeTransport, StillImage, VideoFrame,
};
use crate::test_support::{FakeSocket, connected, json};

fn fixture_bytes(path: &str) -> Vec<u8> {
    let full = format!(
        "{}/../../fixtures/remote_browser/{path}",
        env!("CARGO_MANIFEST_DIR")
    );
    std::fs::read(&full).unwrap_or_else(|e| panic!("reading {full}: {e}"))
}

fn message(path: &str) -> SocketMessage {
    let v: serde_json::Value = serde_json::from_slice(&fixture_bytes(&format!(
        "messages/host_to_client/{path}.json"
    )))
    .unwrap();
    SocketMessage::Text(v.to_string())
}

fn binary(name: &str) -> SocketMessage {
    SocketMessage::Binary(fixture_bytes(&format!("binary_frames/{name}.bin")))
}

#[derive(Default)]
struct Recorder {
    states: Mutex<Vec<RemoteBrowserSnapshot>>,
    video: Mutex<Vec<VideoFrame>>,
    chrome: Mutex<Vec<ChromeBrowserFrame>>,
    stills: Mutex<Vec<StillImage>>,
    closed: Mutex<Vec<Option<RemoteTabClosedReason>>>,
    notices: Mutex<Vec<String>>,
    user_notices: Mutex<Vec<String>>,
    clipboard: Mutex<Vec<(RemoteEditOp, String)>>,
}

impl RemoteBrowserListener for Recorder {
    fn on_state(&self, s: RemoteBrowserSnapshot) {
        lock(&self.states).push(s);
    }
    fn on_video(&self, f: VideoFrame) {
        lock(&self.video).push(f);
    }
    fn on_chrome_frame(&self, f: ChromeBrowserFrame) {
        lock(&self.chrome).push(f);
    }
    fn on_still(&self, s: StillImage) {
        lock(&self.stills).push(s);
    }
    fn on_closed(&self, r: Option<RemoteTabClosedReason>) {
        lock(&self.closed).push(r);
    }
    fn on_notice(&self, n: RemoteBrowserNotice) {
        lock(&self.notices).push(n.message.clone());
        if n.user_facing {
            lock(&self.user_notices).push(n.message);
        }
    }
    fn on_clipboard(&self, op: RemoteEditOp, text: String) {
        lock(&self.clipboard).push((op, text));
    }
}

impl Recorder {
    fn last(&self) -> RemoteBrowserSnapshot {
        lock(&self.states).last().cloned().expect("a snapshot")
    }
}

fn mouse(kind: MouseKind) -> MouseInput {
    MouseInput {
        kind,
        x: 640.0,
        y: 400.0,
        button: Some(MouseButton::Left),
        clicks: 1,
        modifiers: 0,
        dx: 0.0,
        dy: 0.0,
    }
}

#[derive(Default)]
struct DirectSandbox(Arc<FakeSocket>);

impl SandboxChromeTransport for DirectSandbox {
    fn open_sandbox_chrome(
        &self,
        session_id: String,
        account_id: String,
        sink: Arc<MessageSink>,
    ) -> Result<Arc<dyn WebSocketHandle>, TransportError> {
        assert_eq!(session_id, "conv_a");
        assert_ne!(account_id, "");
        sink.opened();
        sink.message(SocketMessage::Text(
            r#"{"type":"ready","read_only":false,"tab_controls":true}"#.into(),
        ));
        Ok(self.0.clone())
    }
}

#[test]
fn sandbox_and_chrome_streams_route_controls_and_acknowledge_frames() {
    let mut h = connected();
    let transport = Arc::new(DirectSandbox::default());
    let opened = lock(&h.sockets.opened).len();
    let sb = h.core.sandbox_chrome_attach(
        "conv_a".into(),
        transport.clone(),
        Arc::new(Recorder::default()),
    );
    sb.start();
    h.pump();
    sb.chrome_tab(ChromeBrowserAction::New);
    h.pump();
    assert!(
        lock(&transport.0.sent)
            .iter()
            .any(|t| t.contains("new_tab"))
    );
    assert_eq!(lock(&h.sockets.opened).len(), opened);
    sb.stop();
    h.pump();
    assert_eq!(lock(&transport.0.closes).len(), 1);

    // Session chrome browser socket receives frames, notices, and sends acks + tab actions.
    let rec = Arc::new(Recorder::default());
    let drv = h.core.chrome_browser_attach(
        "conv_a".into(),
        RemoteBrowserMode::Control,
        None,
        rec.clone(),
    );
    drv.start();
    h.pump();
    let (req, sink, sock) = h.sockets.last();
    assert!(
        req.url
            .ends_with("/v1/sessions/conv_a/resources/chrome_browser/attach")
    );
    sink.opened();
    h.pump();
    assert_eq!(lock(&sock.sent).len(), 0);
    for text in [
        r#"{"type":"state","url":"https://example.org","title":"Test","tab_id":"a","tabs":[{"id":"a"},{"id":"b","title":"Other"}]}"#,
        r#"{"type":"ready","read_only":false,"tab_controls":true}"#,
        r#"{"type":"notice","message":"The page is busy."}"#,
    ] {
        sink.message(SocketMessage::Text(text.into()));
    }
    let header = br#"{"seq":7,"width":480,"height":360}"#;
    let mut bytes = u32::try_from(header.len()).unwrap().to_be_bytes().to_vec();
    bytes.extend_from_slice(header);
    bytes.extend_from_slice(&[0xff, 0xd8, 0xff, 0xd9]);
    sink.message(SocketMessage::Binary(bytes));
    h.pump();
    let snap = rec.last();
    assert_eq!(
        (
            snap.control.unwrap().holder,
            snap.nav.unwrap().title.as_str()
        ),
        (ControlHolder::This, "Test")
    );
    assert_eq!(snap.chrome.unwrap().selected.as_deref(), Some("a"));
    assert_eq!(lock(&rec.user_notices)[0], "The page is busy.");
    assert_eq!(lock(&rec.chrome)[0].jpeg, [0xff, 0xd8, 0xff, 0xd9]);
    drv.chrome_tab(ChromeBrowserAction::Select("b".into()));
    drv.chrome_tab(ChromeBrowserAction::Close("gone".into()));
    drv.chrome_tab(ChromeBrowserAction::New);
    drv.chrome_tab(ChromeBrowserAction::Close("a".into()));
    h.pump();
    let msgs: Vec<serde_json::Value> = lock(&sock.sent)
        .iter()
        .map(|t| serde_json::from_str(t).unwrap())
        .collect();
    assert_eq!(
        msgs,
        [
            serde_json::json!({"type":"frame_ack","seq":7}),
            serde_json::json!({"type":"select_tab","id":"b"}),
            serde_json::json!({"type":"new_tab"}),
            serde_json::json!({"type":"close_tab","id":"a"}),
        ]
    );
}

#[test]
fn remote_browser_attach_control_input_validation_rest_and_close() {
    let mut h = connected();
    let rec = Arc::new(Recorder::default());
    let drv = h.core.remote_browser_attach(
        "conv_a".into(),
        "btab_7f3a9c2e".into(),
        RemoteBrowserMode::Control,
        Some("host_1".into()),
        rec.clone(),
    );
    drv.start();
    h.pump();
    let (req, sink, sock) = h.sockets.last();
    assert!(
        req.url
            .contains("/resources/browsers/btab_7f3a9c2e/attach?mode=control&v=1")
            && req.url.contains("omnigent_slice_key=host_1")
    );
    sink.opened();
    h.pump();
    assert!(lock(&sock.sent)[0].contains(r#""type":"hello""#));
    for m in [
        message("hello"),
        message("nav"),
        binary("h264_idr"),
        binary("h264_delta"),
        binary("jpeg_thumbnail"),
    ] {
        sink.message(m);
    }
    h.pump();
    assert_eq!(
        rec.last().connection,
        RemoteBrowserConnection::Attached {
            mode: RemoteBrowserMode::Control
        }
    );
    assert_eq!((lock(&rec.video).len(), lock(&rec.stills).len()), (2, 1));
    assert_eq!(
        lock(&sock.sent)
            .iter()
            .filter(|f| f.contains(r#""type":"ack""#))
            .count(),
        3
    );

    // Input before taking control notifies; after taking control sends mouse & mapped Mac arrow key.
    drv.mouse(mouse(MouseKind::Down)).unwrap();
    h.pump();
    assert!(
        lock(&rec.notices)
            .iter()
            .any(|n| n.contains("take control first"))
    );
    sink.message(message("control_agent_activity"));
    h.pump();
    assert_eq!(
        rec.last().control.unwrap().agent,
        Some(RemoteBrowserAgentActivity::Active)
    );
    drv.take_control();
    h.pump();
    sink.message(message("control_user_this"));
    h.pump();
    assert_eq!(rec.last().control.unwrap().holder, ControlHolder::This);
    drv.mouse(mouse(MouseKind::Down)).unwrap();
    drv.key(KeyInput {
        kind: KeyKind::RawKeyDown,
        mac_key_code: Some(0x7E),
        hid_usage: None,
        code: None,
        key: "\u{F700}".into(),
        text: None,
        modifiers: 0,
        repeat: false,
    })
    .unwrap();
    h.pump();
    assert!(
        lock(&sock.sent)
            .iter()
            .any(|f| f.contains(r#""code":"ArrowUp""#))
    );
    assert!(matches!(
        drv.mouse(MouseInput {
            button: None,
            ..mouse(MouseKind::Up)
        }),
        Err(CoreError::RemoteBrowser {
            kind: RemoteBrowserErrorKind::InvalidInput,
            ..
        })
    ));
    assert!(
        drv.resize(RemoteViewport {
            w: 10,
            h: 10,
            dpr: 1.0
        })
        .is_err()
    );

    sink.message(message("tab_closed"));
    sink.ended(SocketEnd::Closed {
        code: 4404,
        reason: "tab closed".into(),
    });
    h.pump();
    assert!(matches!(
        rec.last().connection,
        RemoteBrowserConnection::Closed {
            reason: RemoteBrowserClosedReason::TabEnded {
                reason: Some(RemoteTabClosedReason::Crashed),
                ..
            }
        }
    ));
    assert_eq!(
        lock(&rec.closed).as_slice(),
        &[Some(RemoteTabClosedReason::Crashed)]
    );

    // REST list and typed create errors.
    let list: serde_json::Value = serde_json::from_slice(&fixture_bytes("rest/list.json")).unwrap();
    h.http.route(
        "/v1/sessions/conv_a/resources/browsers",
        json(200, &list["body"].to_string()),
    );
    assert_eq!(
        h.call(|c| async move { c.list_remote_browsers("conv_a".into()).await })
            .unwrap()
            .len(),
        2
    );
    let unavail: serde_json::Value =
        serde_json::from_slice(&fixture_bytes("rest/create_unavailable.json")).unwrap();
    h.http.route_method(
        "POST",
        "/v1/sessions/conv_a/resources/browsers",
        json(503, &unavail["body"].to_string()),
    );
    assert!(matches!(
        h.call(|c| async move {
            c.create_remote_browser("conv_a".into(), None, Some("default".into()))
                .await
        })
        .unwrap_err(),
        CoreError::RemoteBrowser {
            kind: RemoteBrowserErrorKind::BrowserUnavailable,
            ..
        }
    ));
    assert!(matches!(
        h.call(|c| async move {
            c.create_remote_browser("conv_a".into(), None, Some("Bad Name".into()))
                .await
        })
        .unwrap_err(),
        CoreError::RemoteBrowser {
            kind: RemoteBrowserErrorKind::InvalidProfile,
            ..
        }
    ));
}

#[test]
fn reconnect_stragglers_drop_release_notice_wording_and_idle_loop() {
    let mut h = connected();
    let rec = Arc::new(Recorder::default());
    let drv = h.core.remote_browser_attach(
        "conv_a".into(),
        "btab_7f3a9c2e".into(),
        RemoteBrowserMode::Control,
        None,
        rec.clone(),
    );
    drv.start();
    h.pump();
    let (_, old_sink, old_sock) = h.sockets.last();
    old_sink.opened();
    old_sink.message(message("hello"));
    h.pump();
    let before = h.sockets.count();
    let held = Arc::strong_count(&old_sock);
    old_sink.ended(SocketEnd::Failed {
        failure: ConnectionFailure::Offline {
            message: "gone".into(),
        },
    });
    h.pump();
    assert!(matches!(
        rec.last().connection,
        RemoteBrowserConnection::Reconnecting { .. }
    ));
    assert!(Arc::strong_count(&old_sock) < held);
    h.advance(120_000);
    assert_eq!(h.sockets.count(), before + 1);
    let (_, new_sink, new_sock) = h.sockets.last();
    new_sink.opened();
    let mut hello: serde_json::Value =
        serde_json::from_slice(&fixture_bytes("messages/host_to_client/hello.json")).unwrap();
    hello["codecs"] = serde_json::json!(["jpeg"]);
    new_sink.message(SocketMessage::Text(hello.to_string()));
    h.pump();
    assert_eq!(rec.last().codecs, ["jpeg"]);
    old_sink.message(binary("h264_idr"));
    h.pump();
    assert_eq!(lock(&rec.video).len(), 0);
    assert_eq!(format!("{drv:?}"), "RemoteBrowserDriver");
    drop(drv);
    h.pump();
    assert_eq!(
        (lock(&new_sock.closes).len(), Arc::strong_count(&rec)),
        (1, 1)
    );

    // Notice wording table.
    for (code, msg, expected, user_facing) in [
        (
            "navigation_failed",
            "dns",
            "The page could not be loaded: dns",
            true,
        ),
        ("unsupported", "not on this host", "Not on this host.", true),
        ("unsupported", "Done.", "Done.", true),
        ("unsupported", "", ".", true),
        (
            "control_not_permitted",
            "x",
            "This browser tab is view-only.",
            true,
        ),
        (
            "not_in_control",
            "x",
            "Take over to control the page.",
            true,
        ),
        (
            "internal",
            "boom",
            "browser host error internal: boom",
            false,
        ),
    ] {
        let described = describe(&Notice::HostError(HostError {
            code: code.into(),
            message: msg.into(),
            fatal: false,
        }));
        assert_eq!(
            (described.message.as_str(), described.user_facing),
            (expected, user_facing)
        );
    }

    // Idle loop: binary send and shutdown timer abort.
    let (mut attach, rx) = idle_loop(
        h.core.inner.host.clone(),
        Arc::clone(&h.core.inner.sessions),
        Some(h.sockets.clone()),
        Arc::new(Recorder::default()),
    );
    let opts = attach.target.options.clone();
    attach.output(AttachOutput::Connect {
        attempt: AttemptId(1),
        options: opts,
    });
    attach.output(AttachOutput::Send {
        attempt: AttemptId(1),
        message: SocketMessage::Binary(vec![1, 2]),
    });
    h.pump();
    assert_eq!(*lock(&h.sockets.last().2.sent_binary), [vec![1, 2]]);
    let (timer, _reg) = AbortHandle::new_pair();
    attach.timers.insert(99, timer.clone());
    attach.tx.unbounded_send(Msg::Shutdown).unwrap();
    futures::executor::block_on(attach.run(rx));
    assert!(timer.is_aborted());
}
