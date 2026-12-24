//! Driver tests of the remote browser surface: the real core over fake host traits, fed the
//! shared protocol fixtures.

#![allow(
    clippy::too_many_lines,
    reason = "each test walks one user journey end to end"
)]

use std::sync::{Arc, Mutex};

use crate::connection::UrlPolicy;
use crate::engine::lock;
use crate::errors::CoreError;
use crate::events::ConnectionPhase;
use crate::host::{SocketEnd, SocketMessage};
use crate::remote_browser::{
    ControlHolder, KeyInput, KeyKind, MouseButton, MouseInput, MouseKind,
    RemoteBrowserAgentActivity, RemoteBrowserClosedReason, RemoteBrowserConnection,
    RemoteBrowserErrorKind, RemoteBrowserListener, RemoteBrowserMode, RemoteBrowserNotice,
    RemoteBrowserSnapshot, RemoteEditOp, RemoteTabClosedReason, RemoteViewport, StillImage,
    VideoFrame,
};
use crate::test_support::{Harness, json};

fn fixture_bytes(path: &str) -> Vec<u8> {
    let full = format!(
        "{}/../../fixtures/remote_browser/{path}",
        env!("CARGO_MANIFEST_DIR")
    );
    std::fs::read(&full).unwrap_or_else(|error| panic!("reading {full}: {error}"))
}

fn message(path: &str) -> SocketMessage {
    let bytes = fixture_bytes(&format!("messages/host_to_client/{path}.json"));
    let value: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
    SocketMessage::Text {
        text: value.to_string(),
    }
}

fn binary(name: &str) -> SocketMessage {
    SocketMessage::Binary {
        bytes: fixture_bytes(&format!("binary_frames/{name}.bin")),
    }
}

fn connected() -> Harness {
    let mut harness = Harness::new(UrlPolicy::Development);
    harness.local_server();
    let core = Arc::clone(&harness.core);
    let phase = harness
        .run(async move { core.connect("http://127.0.0.1:6767".into(), None).await })
        .unwrap();
    assert!(
        matches!(phase, ConnectionPhase::Connected { .. }),
        "{phase:?}"
    );
    harness
}

#[derive(Default)]
pub(crate) struct Recorder {
    states: Mutex<Vec<RemoteBrowserSnapshot>>,
    video: Mutex<Vec<VideoFrame>>,
    chrome: Mutex<Vec<crate::remote_browser::ChromeBrowserFrame>>,
    stills: Mutex<Vec<StillImage>>,
    closed: Mutex<Vec<Option<RemoteTabClosedReason>>>,
    notices: Mutex<Vec<String>>,
    user_notices: Mutex<Vec<String>>,
    clipboard: Mutex<Vec<(RemoteEditOp, String)>>,
}

impl RemoteBrowserListener for Recorder {
    fn on_state(&self, snapshot: RemoteBrowserSnapshot) {
        lock(&self.states).push(snapshot);
    }
    fn on_video(&self, frame: VideoFrame) {
        lock(&self.video).push(frame);
    }
    fn on_chrome_frame(&self, frame: crate::remote_browser::ChromeBrowserFrame) {
        lock(&self.chrome).push(frame);
    }
    fn on_still(&self, still: StillImage) {
        lock(&self.stills).push(still);
    }
    fn on_closed(&self, reason: Option<RemoteTabClosedReason>) {
        lock(&self.closed).push(reason);
    }
    fn on_notice(&self, notice: RemoteBrowserNotice) {
        lock(&self.notices).push(notice.message.clone());
        if notice.user_facing {
            lock(&self.user_notices).push(notice.message);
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

#[test]
fn sandbox_chrome_routes_viewer_controls_without_an_authenticated_http_upgrade() {
    use crate::remote_browser::{ChromeBrowserAction, SandboxChromeTransport};
    use crate::test_support::FakeSocket;

    #[derive(Default)]
    struct Direct(Arc<FakeSocket>);
    impl SandboxChromeTransport for Direct {
        fn open_sandbox_chrome(
            &self,
            session_id: String,
            account_id: String,
            sink: Arc<crate::host::MessageSink>,
        ) -> Result<Arc<dyn crate::host::WebSocketHandle>, crate::http::TransportError> {
            assert_eq!(session_id, "conv_a");
            assert_ne!(account_id, "");
            sink.opened();
            sink.message(SocketMessage::Text {
                text: r#"{"type":"ready","read_only":false,"tab_controls":true}"#.into(),
            });
            Ok(self.0.clone())
        }
    }

    let mut harness = connected();
    let transport = Arc::new(Direct::default());
    let opened = lock(&harness.sockets.opened).len();
    let driver = harness.core.sandbox_chrome_attach(
        "conv_a".into(),
        transport.clone(),
        Arc::new(Recorder::default()),
    );
    driver.start();
    harness.pump();
    driver.chrome_tab(ChromeBrowserAction::New);
    harness.pump();
    assert!(
        lock(&transport.0.sent)
            .iter()
            .any(|text| text.contains("new_tab"))
    );
    assert_eq!(lock(&harness.sockets.opened).len(), opened);
    driver.stop();
    harness.pump();
    assert_eq!(lock(&transport.0.closes).len(), 1);
}

#[test]
fn chrome_stream_uses_one_session_socket_and_acknowledges_each_picture() {
    use crate::remote_browser::ChromeBrowserAction;
    let mut harness = connected();
    let recorder = Arc::new(Recorder::default());
    let driver = harness.core.chrome_browser_attach(
        "conv_a".into(),
        RemoteBrowserMode::Control,
        None,
        recorder.clone(),
    );
    driver.start();
    harness.pump();
    let (request, sink, socket) = harness.sockets.last();
    assert!(
        request
            .url
            .ends_with("/v1/sessions/conv_a/resources/chrome_browser/attach")
    );
    sink.opened();
    harness.pump();
    assert!(lock(&socket.sent).is_empty());
    for text in [
        r#"{"type":"state","url":"https://example.org","title":"Test","tab_id":"a","tabs":[{"id":"a"},{"id":"b","title":"Other"}]}"#,
        r#"{"type":"ready","read_only":false,"tab_controls":true}"#,
        r#"{"type":"notice","message":"The page is busy."}"#,
    ] {
        sink.message(SocketMessage::Text { text: text.into() });
    }
    let header = br#"{"seq":7,"width":480,"height":360}"#;
    let mut bytes = u32::try_from(header.len()).unwrap().to_be_bytes().to_vec();
    bytes.extend_from_slice(header);
    let jpeg = [0xff, 0xd8, 0xff, 0xd9];
    bytes.extend_from_slice(&jpeg);
    sink.message(SocketMessage::Binary { bytes });
    harness.pump();
    let snapshot = recorder.last();
    assert_eq!(snapshot.control.unwrap().holder, ControlHolder::This);
    assert_eq!(snapshot.nav.unwrap().title, "Test");
    let chrome = snapshot.chrome.unwrap();
    assert_eq!(chrome.selected.as_deref(), Some("a"));
    assert_eq!(chrome.pages[1].title, "Other");
    assert!(chrome.tab_controls);
    assert_eq!(lock(&recorder.user_notices)[0], "The page is busy.");
    assert_eq!(lock(&recorder.chrome)[0].jpeg, jpeg);
    driver.chrome_tab(ChromeBrowserAction::Select { id: "b".into() });
    driver.chrome_tab(ChromeBrowserAction::Close { id: "gone".into() });
    driver.chrome_tab(ChromeBrowserAction::New);
    driver.chrome_tab(ChromeBrowserAction::Close { id: "a".into() });
    harness.pump();
    let messages: Vec<serde_json::Value> = lock(&socket.sent)
        .iter()
        .map(|text| serde_json::from_str(text).unwrap())
        .collect();
    assert_eq!(
        messages,
        [
            serde_json::json!({"type":"frame_ack","seq":7}),
            serde_json::json!({"type":"select_tab","id":"b"}),
            serde_json::json!({"type":"new_tab"}),
            serde_json::json!({"type":"close_tab","id":"a"}),
        ]
    );
}

#[test]
fn an_attach_streams_video_takes_control_and_ends_with_the_tab() {
    let mut harness = connected();
    let recorder = Arc::new(Recorder::default());
    let driver = harness.core.remote_browser_attach(
        "conv_a".into(),
        "btab_7f3a9c2e".into(),
        RemoteBrowserMode::Control,
        Some("host_1".into()),
        recorder.clone(),
    );
    driver.start();
    harness.pump();
    let (request, sink, socket) = harness.sockets.last();
    assert!(
        request.url.starts_with(
            "ws://127.0.0.1:6767/v1/sessions/conv_a/resources/browsers/btab_7f3a9c2e/attach?mode=control&v=1"
        ),
        "{}",
        request.url
    );
    assert!(request.url.contains("omnigent_slice_key=host_1"));
    sink.opened();
    harness.pump();
    assert!(lock(&socket.sent)[0].contains(r#""type":"hello""#));
    sink.message(message("hello"));
    sink.message(message("nav"));
    sink.message(binary("h264_idr"));
    sink.message(binary("h264_delta"));
    sink.message(binary("jpeg_thumbnail"));
    harness.pump();
    let snapshot = recorder.last();
    assert_eq!(
        snapshot.connection,
        RemoteBrowserConnection::Attached {
            mode: RemoteBrowserMode::Control
        }
    );
    assert_eq!(snapshot.nav.unwrap().title, "Sign in to GitHub");
    assert_eq!(
        snapshot.viewport,
        Some(RemoteViewport {
            width: 1280,
            height: 800,
            dpr: 1.0
        })
    );
    {
        let video = lock(&recorder.video).clone();
        assert_eq!(video.len(), 2);
        assert!(video[0].keyframe && video[0].format_changed && video[0].params.is_some());
        assert!(!video[1].keyframe);
    }
    assert_eq!(lock(&recorder.stills).len(), 1);
    let acks: Vec<String> = lock(&socket.sent)
        .iter()
        .filter(|frame| frame.contains(r#""type":"ack""#))
        .cloned()
        .collect();
    assert_eq!(acks.len(), 3, "{acks:?}");

    driver.mouse(mouse(MouseKind::Down)).unwrap();
    harness.pump();
    assert!(
        lock(&recorder.notices)
            .iter()
            .any(|notice| notice.contains("take control first")),
        "{:?}",
        lock(&recorder.notices)
    );
    // The agent's DevTools activity reaches the tab's badge.
    sink.message(message("control_agent_activity"));
    harness.pump();
    assert_eq!(
        recorder.last().control.unwrap().agent,
        Some(RemoteBrowserAgentActivity::Active)
    );
    driver.take_control();
    harness.pump();
    sink.message(message("control_user_this"));
    harness.pump();
    assert_eq!(recorder.last().control.unwrap().holder, ControlHolder::This);
    assert_eq!(recorder.last().control.unwrap().agent, None);
    driver.mouse(mouse(MouseKind::Down)).unwrap();
    driver
        .key(KeyInput {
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
    harness.pump();
    let sent = lock(&socket.sent).clone();
    assert!(sent.iter().any(|frame| frame.contains(r#""op":"take""#)));
    assert!(sent.iter().any(|frame| frame.contains(r#""type":"mouse""#)));
    assert!(
        sent.iter()
            .any(|frame| frame.contains(r#""code":"ArrowUp""#)
                && frame.contains(r#""key":"ArrowUp""#)),
        "{sent:?}"
    );

    let rejected = driver.mouse(MouseInput {
        button: None,
        ..mouse(MouseKind::Up)
    });
    assert!(matches!(
        rejected,
        Err(CoreError::RemoteBrowser {
            kind: RemoteBrowserErrorKind::InvalidInput,
            ..
        })
    ));
    assert!(
        driver
            .resize(RemoteViewport {
                width: 10,
                height: 10,
                dpr: 1.0
            })
            .is_err()
    );

    sink.message(message("tab_closed"));
    sink.ended(SocketEnd::Closed {
        code: 4404,
        reason: "tab closed".into(),
    });
    harness.pump();
    assert!(matches!(
        recorder.last().connection,
        RemoteBrowserConnection::Closed {
            reason: RemoteBrowserClosedReason::TabEnded {
                reason: Some(RemoteTabClosedReason::Crashed),
                ..
            }
        }
    ));
    assert_eq!(
        lock(&recorder.closed).as_slice(),
        &[Some(RemoteTabClosedReason::Crashed)]
    );
}

#[test]
fn rest_calls_decode_tabs_and_typed_errors() {
    let mut harness = connected();
    let list = String::from_utf8(fixture_bytes("rest/list.json")).unwrap();
    let list: serde_json::Value = serde_json::from_str(&list).unwrap();
    harness.http.route(
        "/v1/sessions/conv_a/resources/browsers",
        json(200, &list["body"].to_string()),
    );
    let core = Arc::clone(&harness.core);
    let tabs = harness
        .run(async move { core.list_remote_browsers("conv_a".into()).await })
        .unwrap();
    assert_eq!(tabs.len(), 2);
    assert!(tabs[0].needs_attention);
    let unavailable = String::from_utf8(fixture_bytes("rest/create_unavailable.json")).unwrap();
    let unavailable: serde_json::Value = serde_json::from_str(&unavailable).unwrap();
    harness.http.route_method(
        "POST",
        "/v1/sessions/conv_a/resources/browsers",
        json(503, &unavailable["body"].to_string()),
    );
    let core = Arc::clone(&harness.core);
    let error = harness
        .run(async move {
            core.create_remote_browser("conv_a".into(), None, Some("default".into()))
                .await
        })
        .unwrap_err();
    assert!(
        matches!(
            error,
            CoreError::RemoteBrowser {
                kind: RemoteBrowserErrorKind::BrowserUnavailable,
                ..
            }
        ),
        "{error:?}"
    );
    let core = Arc::clone(&harness.core);
    let invalid = harness
        .run(async move {
            core.create_remote_browser("conv_a".into(), None, Some("Bad Name".into()))
                .await
        })
        .unwrap_err();
    assert!(matches!(
        invalid,
        CoreError::RemoteBrowser {
            kind: RemoteBrowserErrorKind::InvalidProfile,
            ..
        }
    ));
}

/// An attach that has said hello, holding control when `control` is set.
fn attached(
    mode: RemoteBrowserMode,
    hello: &str,
    control: bool,
) -> (
    Harness,
    Arc<Recorder>,
    Arc<crate::remote_browser::RemoteBrowserDriver>,
) {
    let mut harness = connected();
    let recorder = Arc::new(Recorder::default());
    let driver = harness.core.remote_browser_attach(
        "conv_a".into(),
        "btab_7f3a9c2e".into(),
        mode,
        None,
        recorder.clone(),
    );
    driver.start();
    harness.pump();
    let (_, sink, _) = harness.sockets.last();
    sink.opened();
    sink.message(message(hello));
    harness.pump();
    if control {
        driver.take_control();
        harness.pump();
        sink.message(message("control_user_this"));
        harness.pump();
    }
    (harness, recorder, driver)
}

fn host_text(body: &serde_json::Value) -> SocketMessage {
    SocketMessage::Text {
        text: body.to_string(),
    }
}

#[test]
fn a_lost_socket_reconnects_and_its_stragglers_do_nothing() {
    let (mut harness, recorder, driver) = attached(RemoteBrowserMode::Control, "hello", false);
    assert_eq!(recorder.last().codecs, ["h264", "jpeg"]);
    let before = harness.sockets.count();
    let (_, old_sink, old_socket) = harness.sockets.last();
    let held = Arc::strong_count(&old_socket);
    old_sink.ended(SocketEnd::Failed {
        failure: crate::host::ConnectionFailure::Offline {
            message: "gone".into(),
        },
    });
    harness.pump();
    assert!(matches!(
        recorder.last().connection,
        RemoteBrowserConnection::Reconnecting { .. }
    ));
    assert!(
        Arc::strong_count(&old_socket) < held,
        "an attach open for days must not keep a socket per drop"
    );
    harness.advance(120_000);
    assert_eq!(harness.sockets.count(), before + 1);
    let (_, new_sink, _) = harness.sockets.last();
    new_sink.opened();
    let mut hello: serde_json::Value =
        serde_json::from_slice(&fixture_bytes("messages/host_to_client/hello.json")).unwrap();
    hello["codecs"] = serde_json::json!(["jpeg"]);
    hello["settings"]["max_fps"] = serde_json::json!(60);
    new_sink.message(host_text(&hello));
    harness.pump();
    assert_eq!(recorder.last().codecs, ["jpeg"]);
    assert_eq!(recorder.last().settings.unwrap().max_fps, 60);
    let video = lock(&recorder.video).len();
    old_sink.message(binary("h264_idr"));
    old_sink.ended(SocketEnd::Failed {
        failure: crate::host::ConnectionFailure::Cancelled,
    });
    harness.pump();
    assert_eq!(lock(&recorder.video).len(), video);
    assert!(matches!(
        recorder.last().connection,
        RemoteBrowserConnection::Attached { .. }
    ));
    assert_eq!(format!("{driver:?}"), "RemoteBrowserDriver");
}

/// Closing a browser tab must let go of the app's listener, and with it the view it retains.
#[test]
fn dropping_the_driver_ends_its_tasks_and_releases_the_listener() {
    let (mut harness, recorder, driver) = attached(RemoteBrowserMode::Control, "hello", false);
    let (_, sink, socket) = harness.sockets.last();
    sink.message(binary("h264_idr"));
    harness.pump();
    assert_eq!(lock(&recorder.video).len(), 1);
    drop(driver);
    harness.pump();
    assert_eq!(lock(&socket.closes).len(), 1, "the socket closes");
    assert_eq!(
        Arc::strong_count(&recorder),
        1,
        "nothing retains the listener"
    );
    drop(sink);
    harness.advance(120_000);
}
