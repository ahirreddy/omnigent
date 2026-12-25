//! Remote browser attach state-machine tests: handshake, media framing, control handoff,
//! input coalescing, v1/v1.1 viewport/edit/touch features, reconnect/watchdog, close codes,
//! and Chrome viewer mode.

use std::fmt::Debug;

use omnigent_protocol::remote_browser::{MouseButton, Quality, modifiers};
use serde::de::DeserializeOwned;
use serde_json::{Value, json};

use super::*;
use crate::client::test_support::json_str;
use crate::realtime::test_support::FixedJitter;
use crate::remote_browser::test_support::{fixture_bytes, fixture_json, message_text};
use AttachInput as In;
use AttachMode as Mode;
use AttachOutput as Out;
use ClientMessage as Msg;
use ConnectionState as State;
use SocketMessage as SM;
use TimerKind as TK;
use TransportError as TE;

struct Harness(RemoteBrowserAttach<FixedJitter>, u64);

fn parse<T: DeserializeOwned>(raw: &str) -> T {
    serde_json::from_str(raw).unwrap()
}
fn stats_cfg(quality: Option<Quality>) -> SettingsUpdate {
    SettingsUpdate {
        quality,
        stats: Some(true),
        ..SettingsUpdate::default()
    }
}

impl Harness {
    fn new(mode: Mode, slice: Option<&str>) -> Self {
        let o = AttachOptions {
            mode,
            slice_key: slice.map(str::to_owned),
        };
        let m = RemoteBrowserAttach::new(AttachConfig::default(), o, FixedJitter(0));
        Self(m, 1_000)
    }
    fn opened(mode: Mode) -> Self {
        let mut h = Self::new(mode, None);
        h.run(In::Start);
        h.open();
        h
    }
    fn holding() -> Self {
        let mut h = Self::opened(Mode::Control);
        h.host("hello");
        h.run(In::TakeControl);
        h.host("control_user_this");
        h
    }
    fn chrome(read_only: bool) -> Self {
        let o = AttachOptions {
            mode: Mode::Control,
            slice_key: Some("host_a".into()),
        };
        let m = RemoteBrowserAttach::new_chrome(AttachConfig::default(), o, FixedJitter(0));
        let mut h = Self(m, 1_000);
        h.run(In::Start);
        assert_eq!(sent(&h.open()), []);
        st(
            &h.text(json!({"type": "ready", "read_only": read_only}).to_string()),
            "Attached",
        );
        h
    }
    fn run(&mut self, input: In) -> Vec<Out> {
        self.0.handle(self.1, input)
    }
    fn attempt(&self) -> AttemptId {
        self.0.current_attempt().expect("attempt")
    }
    fn open(&mut self) -> Vec<Out> {
        let a = self.attempt();
        self.run(In::Opened { attempt: a })
    }
    fn mob(&mut self) -> Vec<Out> {
        let viewport = Viewport {
            w: 390,
            h: 664,
            dpr: 3.0,
        };
        let req = ViewportRequest {
            viewport,
            mobile: MobileEmulation::Layout,
        };
        self.run(In::SetViewport(Some(req)))
    }
    fn recv(&mut self, message: SM) -> Vec<Out> {
        let a = self.attempt();
        self.run(In::Message {
            attempt: a,
            message,
        })
    }
    fn text(&mut self, body: impl Into<String>) -> Vec<Out> {
        self.recv(SM::Text(body.into()))
    }
    fn host(&mut self, name: &str) -> Vec<Out> {
        self.text(message_text(&format!("host_to_client/{name}")))
    }
    fn frame(&mut self, name: &str) -> Vec<Out> {
        self.recv(SM::Binary(fixture_bytes(&format!(
            "binary_frames/{name}.bin"
        ))))
    }
    fn close(&mut self, code: u16, reason: &str) -> Vec<Out> {
        let a = self.attempt();
        let end = SocketEnd::Closed {
            code,
            reason: reason.into(),
        };
        self.run(In::Ended { attempt: a, end })
    }
    fn fire(&mut self, outputs: &[Out], kind: TK) -> Vec<Out> {
        let (token, delay) = timer(outputs, kind).expect("timer");
        self.1 += delay;
        self.run(In::TimerFired { token })
    }
}

fn chk(val: &impl Debug, wants: &str) {
    let text = format!("{val:?}");
    for want in wants.split('|') {
        assert!(text.contains(want), "got {text}, missing {want}");
    }
}
fn timer(outputs: &[Out], kind: TK) -> Option<(TimerToken, u64)> {
    outputs.iter().find_map(|o| match o {
        Out::ScheduleTimer { token, delay_ms } if token.kind == kind => Some((*token, *delay_ms)),
        _ => None,
    })
}
fn state(outputs: &[Out]) -> Option<&State> {
    outputs.iter().rev().find_map(|o| match o {
        Out::ConnectionChanged { state } => Some(state),
        _ => None,
    })
}
fn st(outputs: &[Out], wants: &str) {
    chk(&state(outputs).expect("state"), wants);
}
fn text_sends(outputs: &[Out]) -> impl Iterator<Item = &str> {
    outputs.iter().filter_map(|o| match o {
        Out::Send {
            message: SM::Text(t),
            ..
        } => Some(t.as_str()),
        _ => None,
    })
}
fn sent(outputs: &[Out]) -> Vec<Msg> {
    text_sends(outputs)
        .map(|t| Msg::decode(t).unwrap())
        .collect()
}
fn ntc(outputs: &[Out], wants: &str) {
    let got: Vec<_> = outputs
        .iter()
        .filter(|o| matches!(o, Out::Notice(_)))
        .collect();
    assert_eq!(got.len(), 1, "got {got:?}");
    chk(&got[0], wants);
}
fn chrome_sent(outputs: &[Out]) -> Vec<Value> {
    text_sends(outputs).map(json_str).collect()
}
fn mouse(kind: MouseKind, x: f64) -> MouseEvent {
    let d = matches!(kind, MouseKind::Down | MouseKind::Up);
    MouseEvent {
        kind,
        x,
        y: 10.0,
        button: d.then_some(MouseButton::Left),
        clicks: d.then_some(1),
        modifiers: 0,
        dx: None,
        dy: None,
    }
}
fn key(is_char: bool) -> In {
    let raw = if is_char {
        r#"{"kind":"char","code":"KeyA","key":"a","text":"a","modifiers":0,"repeat":false}"#
    } else {
        r#"{"kind":"rawkeydown","code":"KeyA","key":"a","modifiers":0,"repeat":false}"#
    };
    In::Key(parse(raw))
}

#[test]
fn handshake_frames_and_malformed_recovery() {
    let mut h = Harness::new(Mode::Control, Some("host_1"));
    assert_eq!(h.run(In::SetVisible { visible: false }), []);
    let started = h.run(In::Start);
    chk(&started[1], "slice_key: Some(\"host_1\")");
    let opened = h.open();
    let w = "ClientHello { protocol: 1|mode: Control|visible: false|\"selection\"";
    chk(&sent(&opened), w);
    st(&h.host("hello"), "Attached { mode: Control }");
    for name in ["control_handoff", "viewport", "nav", "cursor", "text_input"] {
        assert!(h.host(name).contains(&Out::TabChanged), "{name}");
    }
    ntc(&h.host("unknown_type"), "UnknownMessage");
    ntc(&h.host("error"), "HostError");
    let kf = h.run(In::RequestKeyframe {
        reason: KeyframeReason::Flush,
    });
    chk(&sent(&kf), "[KeyframeRequest { reason: Flush }]");
    let bad_vp = Viewport {
        w: 10,
        h: 10,
        dpr: 1.0,
    };
    ntc(&h.run(In::Resize(bad_vp)), "BadViewport");
    let idr = h.frame("h264_idr");
    chk(&sent(&idr), "[Ack { seq: 1 }]");
    chk(&idr[1], "stream_id: 7|keyframe: true|format_changed: true");
    for (name, want) in [
        ("h264_delta", "keyframe: false"),
        (
            "h264_format_change_idr",
            "stream_id: 8|format_changed: true",
        ),
        ("extended_header", "stream_id: 8"),
        ("jpeg_still", "Still { kind: Still|jpeg: [255, 216"),
        ("jpeg_thumbnail", "Still { kind: Thumbnail"),
    ] {
        chk(&h.frame(name)[1], want);
    }
    ntc(&h.frame("unknown_kind"), "UnknownMediaKind { kind: 200 }");
    let gap = sent(&h.frame("invalid_header_len"));
    chk(&gap, "[Ack { seq: 9 }, KeyframeRequest { reason: Gap }]");
    ntc(&h.frame("invalid_bad_magic"), "BadMagic");
    ntc(&h.frame("h264_delta"), "AwaitingKeyframe { stream_id: 7 }");
}

#[test]
fn control_coalescing_view_gating_and_v1_1_features() {
    let mut h = Harness::opened(Mode::Control);
    h.run(In::TakeControl);
    chk(&sent(&h.host("hello")), "Control { op: Take }");
    h.host("control_user_this");
    assert_eq!(
        sent(&h.run(In::Mouse(mouse(MouseKind::Move, 1.0)))).len(),
        1
    );
    h.1 += 4;
    let queued = h.run(In::Mouse(mouse(MouseKind::Move, 2.0)));
    assert_eq!(sent(&queued), []);
    h.1 += 2;
    h.run(In::Mouse(mouse(MouseKind::Move, 3.0)));
    let msgs = sent(&h.run(key(false)));
    assert!(matches!(&msgs[0], Msg::Mouse(e) if (e.x - 3.0).abs() < f64::EPSILON));
    assert!(matches!(&msgs[1], Msg::Key(_)));
    let dlg = parse(r#"{"id":"d1","accept":true,"text":"ok"}"#);
    chk(
        &sent(&h.run(In::DialogReply(dlg))),
        "DialogReply|\"d1\"|accept: true",
    );
    ntc(
        &h.run(In::Mouse(mouse(MouseKind::Move, f64::NAN))),
        "InvalidInput",
    );
    h.run(In::ReleaseControl);
    h.host("control_agent");
    ntc(&h.run(key(false)), "NotInControl");
    let mut view = Harness::opened(Mode::View);
    view.host("hello_view_handoff");
    ntc(&view.run(In::TakeControl), "ReadOnly");
    let hi = In::UpdateSettings(stats_cfg(Some(Quality::High)));
    assert_eq!(sent(&view.run(hi)), [Msg::Settings(stats_cfg(None))]);
    let mut v11 = Harness::opened(Mode::Control);
    v11.host("hello_v1_1");
    assert_eq!(sent(&v11.mob()), []);
    v11.run(In::TakeControl);
    let w_mob = "Resize(|w: 390|h: 664|dpr: 3.0|Some(Control)|Some(Layout)";
    chk(&sent(&v11.host("control_user_this")), w_mob);
    let touch: TouchEvent = parse(r#"{"kind":"start","id":1,"x":10,"y":20,"modifiers":0}"#);
    let copy = EditCommand {
        op: EditOp::Copy,
        text: None,
    };
    let paste = EditCommand {
        op: EditOp::Paste,
        text: None,
    };
    chk(
        &sent(&v11.run(In::Edit(copy.clone()))),
        "[Edit(EditCommand { op: Copy",
    );
    assert_eq!(
        sent(&v11.run(In::Touch(touch.clone()))),
        [Msg::Touch(touch.clone())]
    );
    ntc(&v11.run(In::Edit(paste)), "BadPaste { bytes: 0 }");
    chk(&v11.host("clipboard_v1_1"), "Clipboard { op: Copy");
    let mut v1 = Harness::holding();
    chk(
        &sent(&v1.mob()),
        "Resize(|w: 390|h: 664|dpr: 3.0|scope: None|mobile: None",
    );
    ntc(&v1.run(In::Edit(copy)), "Unsupported");
    ntc(&v1.run(In::Touch(touch)), "Unsupported");
    let mut hello = fixture_json("messages/host_to_client/hello_v1_1.json");
    hello["features"] = json!(["viewport_scope"]);
    let mut sc = Harness::opened(Mode::Control);
    sc.text(hello.to_string());
    sc.run(In::TakeControl);
    sc.host("control_user_this");
    ntc(&sc.mob(), "Unsupported");
}

#[test]
fn reconnect_watchdog_close_codes_and_stop() {
    let mut h = Harness::holding();
    h.run(In::UpdateSettings(stats_cfg(None)));
    let lost = h.close(1006, "");
    st(&lost, "Reconnecting|failures: 1");
    h.fire(&lost, TK::Reconnect);
    h.open();
    let old_c = r#""control":{"holder":null,"owner":"agent"}"#;
    let new_c = r#""control":{"holder":null,"owner":"user","user_id":"user_1"}"#;
    let base = message_text("host_to_client/hello").replace(old_c, new_c);
    chk(
        &sent(&h.text(base)),
        "Control { op: Take }|stats: Some(true)",
    );
    let mut bud = Harness::new(Mode::Control, None);
    bud.run(In::Start);
    bud.0.config.max_reconnects = 1;
    let a1 = bud.attempt();
    let err = TE::Timeout {
        message: "slow".into(),
    };
    let r1 = bud.run(In::ConnectFailed {
        attempt: a1,
        error: err,
    });
    bud.fire(&r1, TK::Reconnect);
    let a2 = bud.attempt();
    let end = SocketEnd::HandshakeRejected { status: 503 };
    let ex = bud.run(In::Ended { attempt: a2, end });
    st(&ex, "ReconnectBudgetExhausted|attempts: 1");
    assert_eq!(state(&bud.run(In::Foreground)), Some(&State::Connecting));
    let mut rep = Harness::new(Mode::View, Some("host_1"));
    rep.run(In::Start);
    rep.open();
    chk(&rep.close(4400, "wrong"), "slice_key: None");
    rep.open();
    st(&rep.close(4400, "wrong"), "WrongReplica");
    let mut wd_h = Harness::new(Mode::Control, None);
    wd_h.run(In::Start);
    let opened = wd_h.open();
    wd_h.host("hello");
    chk(
        &sent(&wd_h.fire(&opened, TK::Ping)),
        "[Ping { nonce: \"p1\" }]",
    );
    let (wd, delay) = timer(&opened, TK::Watchdog).unwrap();
    wd_h.1 = 1_000 + delay - 5_000;
    wd_h.host("pong");
    wd_h.1 = 1_000 + delay;
    let (wd2, rem) = timer(&wd_h.run(In::TimerFired { token: wd }), TK::Watchdog).unwrap();
    wd_h.1 += rem;
    st(&wd_h.run(In::TimerFired { token: wd2 }), "Stalled");
    let mut stop = Harness::holding();
    let old = stop.attempt();
    let (tok, _) = timer(&stop.close(1006, ""), TK::Reconnect).unwrap();
    let nav = SM::Text(message_text("host_to_client/nav"));
    assert_eq!(
        stop.run(In::Message {
            attempt: old,
            message: nav
        }),
        []
    );
    let stopped = stop.run(In::Stop);
    assert!(stopped.contains(&Out::CancelTimer { token: tok }));
    assert_eq!(state(&stopped), Some(&State::Stopped));
}

#[test]
fn close_codes_contract_and_chrome_viewer() {
    let mut ended = Harness::holding();
    ended.host("tab_closed");
    chk(
        &ended.close(4404, "tab").last(),
        "TabEnded { reason: Some(Crashed) }",
    );
    for (code, reason, prefix) in [
        (1000, "", "Closed { reason: ServerClosed { code: 1000"),
        (
            1008,
            "authentication required",
            "Failed { error: AuthenticationRequired",
        ),
        (4403, "", "Failed { error: AccessDenied"),
        (4426, "", "Failed { error: ProtocolUnsupported"),
        (4500, "", "Failed { error: ServerError"),
    ] {
        let out = Harness::holding().close(code, reason);
        let reached = format!("{:?}", state(&out).unwrap());
        assert!(reached.starts_with(prefix), "{code}: {reached}");
    }
    let mut mismatch = Harness::opened(Mode::Control);
    let fut = message_text("host_to_client/hello").replace(r#""protocol":1"#, r#""protocol":2"#);
    st(&mismatch.text(fut), "ProtocolUnsupported");
    ntc(&Harness::holding().text("{"), "MalformedMessage");
    let mut v = Harness::chrome(false);
    let wd = v.0.watchdog_timer.unwrap();
    let frame = |seq: u64| {
        let hdr = json!({"seq": seq, "width": 480, "height": 360}).to_string();
        let mut b = u32::try_from(hdr.len()).unwrap().to_be_bytes().to_vec();
        b.extend_from_slice(hdr.as_bytes());
        b.extend_from_slice(&[0xff, 0xd8, 0xff, 0xd9]);
        SM::Binary(b)
    };
    chk(&v.recv(frame(3)), "ChromeFrame");
    let ack = chrome_sent(&v.recv(frame(2)));
    assert_eq!(ack, [json_str(r#"{"type":"frame_ack","seq":2}"#)]);
    v.1 += v.0.config.silence_timeout_ms;
    assert_eq!(v.run(In::TimerFired { token: wd }), []);
    let mut down = mouse(MouseKind::Down, 23.5);
    down.modifiers = modifiers::ALT | modifiers::SHIFT | modifiers::LEFT_BUTTON;
    let press = chrome_sent(&v.run(In::Mouse(down))).pop().unwrap();
    assert_eq!(
        json!([press["x"], press["buttons"], press["modifiers"]]),
        json!([23.5, 1, 9])
    );
    assert_eq!(
        chrome_sent(&v.run(key(true)))[0],
        json_str(r#"{"type":"text","text":"a"}"#)
    );
    let mut ro = Harness::chrome(true);
    assert_eq!(chrome_sent(&ro.run(key(false))).len(), 0);
    let want_r =
        json_str(r#"{"type":"resize","width":390,"height":664,"device_scale_factor":2.0}"#);
    assert_eq!(chrome_sent(&ro.mob()), [want_r]);
    let res = Harness::chrome(false).close(4404, "");
    st(&res, "Failed");
    assert!(!res.iter().any(|o| matches!(o, Out::TabEnded { .. })));
}
