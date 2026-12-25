//! Remote browser attach driver, sandbox chrome, REST, and reconnect tests.

#![allow(
    clippy::too_many_lines,
    reason = "end-to-end browser attach and reconnect journeys check protocol ordering"
)]

use std::sync::{Arc, Mutex};

use serde_json::{Value, json as jv};

use crate::engine::lock;
use crate::errors::CoreError;
use crate::host::{MessageSink, SocketEnd, SocketMessage, TransportError, WebSocketHandle};
use crate::remote_browser::{
    ChromeBrowserAction, ChromeBrowserFrame, ControlHolder, KeyInput, KeyKind, MouseButton,
    MouseInput, MouseKind, RemoteBrowserClosedReason, RemoteBrowserConnection,
    RemoteBrowserErrorKind, RemoteBrowserListener, RemoteBrowserMode, RemoteBrowserNotice,
    RemoteBrowserSnapshot, RemoteEditOp, RemoteTabClosedReason, SandboxChromeTransport, StillImage,
    VideoFrame,
};
use crate::test_support::{FakeSocket, connected, json, offline_failure};

fn fixture_bytes(path: &str) -> Vec<u8> {
    let full = format!(
        "{}/../../fixtures/remote_browser/{path}",
        env!("CARGO_MANIFEST_DIR")
    );
    std::fs::read(&full).unwrap_or_else(|e| panic!("reading {full}: {e}"))
}

fn message(path: &str) -> SocketMessage {
    let v: Value = serde_json::from_slice(&fixture_bytes(&format!(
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
        lock(&self.notices).push(n.message);
    }
    fn on_clipboard(&self, _: RemoteEditOp, _: String) {}
}
impl Recorder {
    fn last(&self) -> RemoteBrowserSnapshot {
        lock(&self.states).last().cloned().expect("a snapshot")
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
        assert!(session_id == "conv_a" && !account_id.is_empty());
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
    let opened = h.sockets.count();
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
            && h.sockets.count() == opened
    );
    sb.stop();
    h.pump();
    assert_eq!(lock(&transport.0.closes).len(), 1);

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
    for text in [
        r#"{"type":"state","url":"https://example.org","title":"Test","tab_id":"a","tabs":[{"id":"a"},{"id":"b"}]}"#,
        r#"{"type":"ready","read_only":false,"tab_controls":true}"#,
        r#"{"type":"notice","message":"Busy."}"#,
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
            snap.nav.unwrap().title.as_str(),
            snap.chrome.unwrap().selected.as_deref()
        ),
        (ControlHolder::This, "Test", Some("a"))
    );
    assert_eq!(
        (
            lock(&rec.notices)[0].as_str(),
            lock(&rec.chrome)[0].jpeg.as_slice()
        ),
        ("Busy.", &[0xff, 0xd8, 0xff, 0xd9][..])
    );
    drv.chrome_tab(ChromeBrowserAction::Select("b".into()));
    drv.chrome_tab(ChromeBrowserAction::Close("gone".into()));
    drv.chrome_tab(ChromeBrowserAction::New);
    h.pump();
    let msgs: Vec<Value> = lock(&sock.sent)
        .iter()
        .map(|t| serde_json::from_str(t).unwrap())
        .collect();
    assert_eq!(
        msgs,
        [
            jv!({"type":"frame_ack","seq":7}),
            jv!({"type":"select_tab","id":"b"}),
            jv!({"type":"new_tab"})
        ]
    );
}

#[test]
fn remote_browser_attach_control_reconnect_rest_and_drop() {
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
    for m in [
        message("hello"),
        message("nav"),
        binary("h264_idr"),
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
    assert_eq!((lock(&rec.video).len(), lock(&rec.stills).len()), (1, 1));

    drv.take_control();
    h.pump();
    sink.message(message("control_user_this"));
    h.pump();
    let click = MouseInput {
        kind: MouseKind::Down,
        x: 640.0,
        y: 400.0,
        button: Some(MouseButton::Left),
        clicks: 1,
        modifiers: 0,
        dx: 0.0,
        dy: 0.0,
    };
    drv.mouse(click).unwrap();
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

    let before = h.sockets.count();
    sink.ended(SocketEnd::Failed {
        failure: offline_failure(),
    });
    h.pump();
    assert!(matches!(
        rec.last().connection,
        RemoteBrowserConnection::Reconnecting { .. }
    ));
    h.advance(120_000);
    assert_eq!(h.sockets.count(), before + 1);
    let (_, new_sink, new_sock) = h.sockets.last();
    new_sink.opened();
    new_sink.message(message("hello"));
    h.pump();
    sink.message(binary("h264_idr"));
    h.pump();
    assert_eq!(lock(&rec.video).len(), 1);
    new_sink.message(message("tab_closed"));
    new_sink.ended(SocketEnd::Closed {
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
    drop(drv);
    h.pump();
    assert_eq!(
        (lock(&new_sock.closes).len(), Arc::strong_count(&rec)),
        (0, 1)
    );

    let list: Value = serde_json::from_slice(&fixture_bytes("rest/list.json")).unwrap();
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
