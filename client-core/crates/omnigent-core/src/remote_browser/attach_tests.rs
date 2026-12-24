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
        let slice_key = slice.map(str::to_owned);
        let o = AttachOptions { mode, slice_key };
        let m = RemoteBrowserAttach::new(AttachConfig::default(), o, FixedJitter(0));
        Self(m, 1_000)
    }

    fn started(mode: Mode, slice: Option<&str>) -> Self {
        let mut h = Self::new(mode, slice);
        h.run(In::Start);
        h
    }

    fn opened(mode: Mode) -> Self {
        let mut h = Self::started(mode, None);
        h.open();
        h
    }

    fn attached() -> Self {
        let mut h = Self::opened(Mode::Control);
        h.host("hello");
        h
    }

    fn holding() -> Self {
        let mut h = Self::attached();
        h.run(In::TakeControl);
        h.host("control_user_this");
        h
    }

    fn chrome(read_only: bool) -> Self {
        let (mode, slice_key) = (Mode::Control, Some("host_a".into()));
        let o = AttachOptions { mode, slice_key };
        let m = RemoteBrowserAttach::new_chrome(AttachConfig::default(), o, FixedJitter(0));
        let mut h = Self(m, 1_000);
        h.run(In::Start);
        assert_eq!(sent(&h.open()), []);
        let ready = json!({"type": "ready", "read_only": read_only}).to_string();
        st(&h.text(ready), "Attached");
        h
    }

    fn run(&mut self, input: In) -> Vec<Out> {
        self.0.handle(self.1, input)
    }

    fn attempt(&self) -> AttemptId {
        self.0.current_attempt().expect("attempt in flight")
    }

    fn open(&mut self) -> Vec<Out> {
        let attempt = self.attempt();
        self.run(In::Opened { attempt })
    }

    fn vis(&mut self, visible: bool) -> Vec<Out> {
        self.run(In::SetVisible { visible })
    }

    fn mob(&mut self) -> Vec<Out> {
        let (viewport, mobile) = (
            Viewport {
                w: 390,
                h: 664,
                dpr: 3.0,
            },
            MobileEmulation::Layout,
        );
        self.run(In::SetViewport(Some(ViewportRequest { viewport, mobile })))
    }

    fn edit(&mut self, op: EditOp) -> Vec<Out> {
        self.run(In::Edit(EditCommand { op, text: None }))
    }

    fn tick(&mut self, token: TimerToken) -> Vec<Out> {
        self.run(In::TimerFired { token })
    }

    fn mouse(&mut self, kind: MouseKind, x: f64) -> Vec<Out> {
        self.run(In::Mouse(mouse(kind, x)))
    }

    fn key(&mut self, is_char: bool) -> Vec<Out> {
        let raw = if is_char {
            r#"{"kind":"char","code":"KeyA","key":"a","text":"a","modifiers":0,"repeat":false}"#
        } else {
            r#"{"kind":"rawkeydown","code":"KeyA","key":"a","modifiers":0,"repeat":false}"#
        };
        self.run(In::Key(parse(raw)))
    }

    fn recv(&mut self, message: SM) -> Vec<Out> {
        let attempt = self.attempt();
        self.run(In::Message { attempt, message })
    }

    fn text(&mut self, body: impl Into<String>) -> Vec<Out> {
        self.recv(SM::Text(body.into()))
    }

    fn host(&mut self, name: &str) -> Vec<Out> {
        self.text(message_text(&format!("host_to_client/{name}")))
    }

    fn frame(&mut self, name: &str) -> Vec<Out> {
        let p = format!("binary_frames/{name}.bin");
        self.recv(SM::Binary(fixture_bytes(&p)))
    }

    fn end(&mut self, end: SocketEnd) -> Vec<Out> {
        let attempt = self.attempt();
        self.run(In::Ended { attempt, end })
    }

    fn close(&mut self, code: u16, reason: &str) -> Vec<Out> {
        let reason = reason.to_owned();
        self.end(SocketEnd::Closed { code, reason })
    }

    fn fire(&mut self, outputs: &[Out], kind: TK) -> Vec<Out> {
        let (token, delay) = timer(outputs, kind).expect("timer");
        self.1 += delay;
        self.tick(token)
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
    let (button, clicks) = (d.then_some(MouseButton::Left), d.then_some(1));
    MouseEvent {
        kind,
        x,
        y: 10.0,
        button,
        clicks,
        modifiers: 0,
        dx: None,
        dy: None,
    }
}

#[test]
fn handshake_hello_features_tab_updates_visibility_and_stills() {
    let mut h = Harness::new(Mode::Control, Some("host_1"));
    assert_eq!(h.vis(false), []);
    let started = h.run(In::Start);
    assert_eq!(state(&started), Some(&State::Connecting));
    chk(&started[1], "slice_key: Some(\"host_1\")");
    let opened = h.open();
    let w = "ClientHello { protocol: 1|mode: Control|visible: false|[\"selection\", \"scroll_metrics\"]";
    chk(&sent(&opened), w);
    assert!(timer(&opened, TK::Watchdog).is_some() && timer(&opened, TK::Ping).is_some());
    st(&h.host("hello"), "Attached { mode: Control }");
    for name in ["control_handoff", "viewport", "nav", "cursor", "text_input"] {
        assert!(h.host(name).contains(&Out::TabChanged), "{name}");
    }
    let url = &h.0.tab().nav.as_ref().unwrap().url;
    assert_eq!(url, "https://github.com/login");
    ntc(&h.host("unknown_type"), "UnknownMessage");
    ntc(&h.host("error"), "HostError");
    chk(&sent(&h.vis(true)), "[Visibility { visible: true }]");
    let kf = h.run(In::RequestKeyframe {
        reason: KeyframeReason::Flush,
    });
    chk(&sent(&kf), "[KeyframeRequest { reason: Flush }]");
    let vp = Viewport {
        w: 10,
        h: 10,
        dpr: 1.0,
    };
    ntc(&h.run(In::Resize(vp)), "BadViewport");
}

#[test]
fn binary_video_still_and_malformed_frame_recovery() {
    let mut h = Harness::attached();
    let idr = h.frame("h264_idr");
    chk(&sent(&idr), "[Ack { seq: 1 }]");
    chk(&idr[1], "stream_id: 7|keyframe: true|format_changed: true");
    for row in [
        "h264_delta => keyframe: false",
        "h264_format_change_idr => stream_id: 8|format_changed: true",
        "extended_header => stream_id: 8",
        "jpeg_still => Still { kind: Still|jpeg: [255, 216",
        "jpeg_thumbnail => Still { kind: Thumbnail",
    ] {
        let (name, want) = row.split_once(" => ").unwrap();
        chk(&h.frame(name)[1], want);
    }
    ntc(&h.frame("unknown_kind"), "UnknownMediaKind { kind: 200 }");
    let bad = sent(&h.frame("invalid_header_len"));
    chk(&bad, "[Ack { seq: 9 }, KeyframeRequest { reason: Gap }]");
    let magic = h.frame("invalid_bad_magic");
    assert_eq!(sent(&magic), []);
    ntc(&magic, "BadMagic");
    ntc(&h.frame("h264_delta"), "AwaitingKeyframe { stream_id: 7 }");
    let idr2 = h.frame("h264_idr");
    chk(&idr2[1], "keyframe: true|format_changed: false");
}

#[test]
fn control_handoff_input_coalescing_dialog_and_view_mode_gating() {
    let mut h = Harness::opened(Mode::Control);
    h.run(In::TakeControl);
    chk(&sent(&h.host("hello")), "Control { op: Take }");
    h.host("control_user_this");
    assert!(h.0.tab().holds_control());
    assert_eq!(sent(&h.mouse(MouseKind::Move, 1.0)).len(), 1);
    h.1 += 4;
    let queued = h.mouse(MouseKind::Move, 2.0);
    assert_eq!(sent(&queued), []);
    h.1 += 2;
    h.mouse(MouseKind::Move, 3.0);
    let msgs = sent(&h.key(false));
    assert!(matches!(&msgs[0], Msg::Mouse(e) if (e.x - 3.0).abs() < f64::EPSILON));
    assert!(matches!(&msgs[1], Msg::Key(_)));
    assert_eq!(sent(&h.fire(&queued, TK::InputFlush)), []);
    let r = sent(&h.run(In::DialogReply(parse(
        r#"{"id":"d1","accept":true,"text":"ok"}"#,
    ))));
    chk(&r, "DialogReply|\"d1\"|accept: true|\"ok\"");
    let ime = parse(r#"{"op":"commit","text":"日本","replacement":{"start":0,"end":3}}"#);
    let nav = parse(r#"{"op":"navigate","url":"https://example.com/"}"#);
    assert_eq!(sent(&h.run(In::Ime(ime))).len(), 1);
    assert_eq!(sent(&h.run(In::Nav(nav))).len(), 1);
    ntc(&h.mouse(MouseKind::Move, f64::NAN), "InvalidInput");
    h.run(In::ReleaseControl);
    h.host("control_agent");
    ntc(&h.key(false), "NotInControl");
    let mut view = Harness::opened(Mode::View);
    view.host("hello_view_handoff");
    ntc(&view.run(In::TakeControl), "ReadOnly");
    let hi = In::UpdateSettings(stats_cfg(Some(Quality::High)));
    assert_eq!(sent(&view.run(hi)), [Msg::Settings(stats_cfg(None))]);
    let st_in = In::RequestStill {
        kind: StillKind::Thumbnail,
    };
    assert_eq!(sent(&view.run(st_in)).len(), 1);
}

#[test]
fn viewport_scoping_edit_and_touch_across_v1_and_v1_1_hosts() {
    let mut h = Harness::opened(Mode::Control);
    h.host("hello_v1_1");
    assert_eq!(sent(&h.mob()), []);
    h.run(In::TakeControl);
    let w_mob = "Resize(|w: 390|h: 664|dpr: 3.0|Some(Control)|Some(Layout)";
    chk(&sent(&h.host("control_user_this")), w_mob);
    assert_eq!(sent(&h.host("viewport_control_v1_1")), []);
    let w_off = "Resize(|w: 1280|h: 800|dpr: 1.0|Some(Control)|Some(Off)";
    chk(&sent(&h.run(In::SetViewport(None))), w_off);
    let touch: TouchEvent = parse(r#"{"kind":"start","id":1,"x":10,"y":20,"modifiers":0}"#);
    let e_out = sent(&h.edit(EditOp::Copy));
    chk(&e_out, "[Edit(EditCommand { op: Copy");
    let got_t = sent(&h.run(In::Touch(touch.clone())));
    assert_eq!(got_t, [Msg::Touch(touch.clone())]);
    ntc(&h.edit(EditOp::Paste), "BadPaste { bytes: 0 }");
    chk(&h.host("clipboard_v1_1"), "Clipboard { op: Copy");
    assert!(h.host("selection_v1_1").contains(&Out::TabChanged));
    assert!(h.host("scroll_v1_1").contains(&Out::TabChanged));
    let mut v1 = Harness::holding();
    let w_v1 = "Resize(|w: 390|h: 664|dpr: 3.0|scope: None|mobile: None";
    chk(&sent(&v1.mob()), w_v1);
    v1.text(r#"{"type":"viewport","w":390,"h":664,"dpr":3}"#);
    let w_rel = "w: 1280|h: 800|scope: None|mobile: None|Release";
    chk(&sent(&v1.run(In::ReleaseControl)), w_rel);
    ntc(&v1.edit(EditOp::Copy), "Unsupported");
    ntc(&v1.run(In::Touch(touch)), "Unsupported");
    let mut hello = fixture_json("messages/host_to_client/hello_v1_1.json");
    hello["features"] = json!(["viewport_scope"]);
    let mut sc = Harness::opened(Mode::Control);
    sc.text(hello.to_string());
    sc.run(In::TakeControl);
    sc.host("control_user_this");
    ntc(&sc.mob(), "Unsupported");
    assert!(!sc.mob().iter().any(|o| matches!(o, Out::Notice(_))));
}

#[test]
fn reconnect_grace_period_budget_foreground_and_wrong_replica() {
    let mut h = Harness::holding();
    h.run(In::UpdateSettings(stats_cfg(None)));
    let lost = h.close(1006, "");
    st(&lost, "Reconnecting|failures: 1");
    h.fire(&lost, TK::Reconnect);
    h.open();
    let base = message_text("host_to_client/hello");
    let old_c = r#""control":{"holder":null,"owner":"agent"}"#;
    let new_c = r#""control":{"holder":null,"owner":"user","user_id":"user_1"}"#;
    let g_out = sent(&h.text(base.replace(old_c, new_c)));
    chk(&g_out, "Control { op: Take }|stats: Some(true)");
    let mut post = Harness::holding();
    let lost = post.close(1012, "restart");
    post.fire(&lost, TK::Reconnect);
    post.open();
    assert_eq!(sent(&post.host("hello")), []);
    let mut other = Harness::holding();
    other.host("control_user_other");
    assert!(!other.0.wants_control());
    let mut bud = Harness::started(Mode::Control, None);
    bud.0.config.max_reconnects = 1;
    let a1 = bud.attempt();
    let error = TE::Timeout {
        message: "slow".into(),
    };
    let r1 = bud.run(In::ConnectFailed { attempt: a1, error });
    bud.fire(&r1, TK::Reconnect);
    let ex = bud.end(SocketEnd::HandshakeRejected { status: 503 });
    st(&ex, "ReconnectBudgetExhausted|attempts: 1");
    assert_eq!(state(&bud.run(In::Foreground)), Some(&State::Connecting));
    let mut rep = Harness::started(Mode::View, Some("host_1"));
    rep.open();
    chk(&rep.close(4400, "wrong replica"), "slice_key: None");
    rep.open();
    st(&rep.close(4400, "wrong replica"), "WrongReplica");
}

#[test]
fn ping_watchdog_clock_jump_stop_and_stale_attempt_guards() {
    let mut h = Harness::started(Mode::Control, None);
    let opened = h.open();
    h.host("hello");
    let ping = sent(&h.fire(&opened, TK::Ping));
    chk(&ping, "[Ping { nonce: \"p1\" }]");
    let (wd, delay) = timer(&opened, TK::Watchdog).unwrap();
    h.1 = 1_000 + delay - 5_000;
    h.host("pong");
    h.1 = 1_000 + delay;
    let (wd2, rem) = timer(&h.tick(wd), TK::Watchdog).unwrap();
    assert_eq!(rem, 25_000);
    h.1 += rem;
    st(&h.tick(wd2), "Stalled");
    let mut jump = Harness::started(Mode::Control, None);
    jump.1 = 1_000_000;
    let (wd, _) = timer(&jump.open(), TK::Watchdog).unwrap();
    jump.1 = 5;
    let fired = jump.tick(wd);
    assert!(state(&fired).is_none() && timer(&fired, TK::Watchdog).is_some());
    let mut stop = Harness::attached();
    let old = stop.attempt();
    let (tok, _) = timer(&stop.close(1006, ""), TK::Reconnect).unwrap();
    let message = SM::Text(message_text("host_to_client/nav"));
    let stale = stop.run(In::Message {
        attempt: old,
        message,
    });
    assert_eq!(stale, []);
    let stopped = stop.run(In::Stop);
    assert!(stopped.contains(&Out::CancelTimer { token: tok }));
    assert_eq!(state(&stopped), Some(&State::Stopped));
    assert_eq!(stop.tick(tok), []);
}

#[test]
fn close_codes_handshake_errors_tab_closed_and_contract_violations() {
    let mut ended = Harness::attached();
    ended.host("tab_closed");
    let last = ended.close(4404, "tab closed");
    chk(&last.last(), "TabEnded { reason: Some(Crashed) }");
    for row in [
        "1000||Closed { reason: ServerClosed { code: 1000",
        "1008|authentication required|Failed { error: AuthenticationRequired",
        "1008|not authorized|Failed { error: AccessDenied",
        "4403||Failed { error: AccessDenied",
        "4426||Failed { error: ProtocolUnsupported",
        "1002||Failed { error: ProtocolViolation",
        "4500||Failed { error: ServerError",
        "1013||Reconnecting { reason: SocketClosed { code: 1013",
        "1006||Reconnecting { reason: SocketClosed { code: 1006",
    ] {
        let mut p = row.split('|');
        let code: u16 = p.next().unwrap().parse().unwrap();
        let (reason, prefix) = (p.next().unwrap(), p.next().unwrap());
        let out = Harness::attached().close(code, reason);
        let reached = format!("{:?}", state(&out).unwrap());
        assert!(reached.starts_with(prefix), "{code}: {reached}");
    }
    let mut auth = Harness::started(Mode::Control, None);
    let rej = auth.end(SocketEnd::HandshakeRejected { status: 401 });
    assert!(matches!(state(&rej), Some(State::Failed { error }) if error.requires_sign_in()));
    let mut mismatch = Harness::opened(Mode::Control);
    let future = message_text("host_to_client/hello").replace(r#""protocol":1"#, r#""protocol":2"#);
    st(&mismatch.text(future), "ProtocolUnsupported");
    let mut early = Harness::started(Mode::Control, None);
    st(&early.host("hello"), "HostContract");
    ntc(&Harness::attached().text("{"), "MalformedMessage");
}

#[test]
fn chrome_viewer_framing_input_read_only_resize_and_failure_codes() {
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
    assert_eq!(v.tick(wd), []);
    let mut down = mouse(MouseKind::Down, 23.5);
    down.modifiers = modifiers::ALT | modifiers::SHIFT | modifiers::LEFT_BUTTON;
    let press = chrome_sent(&v.run(In::Mouse(down))).pop().unwrap();
    let got_p = json!([press["x"], press["buttons"], press["modifiers"]]);
    assert_eq!(got_p, json!([23.5, 1, 9]));
    let ch = chrome_sent(&v.key(true));
    assert_eq!(ch[0], json_str(r#"{"type":"text","text":"a"}"#));
    let mut ro = Harness::chrome(true);
    assert_eq!(chrome_sent(&ro.key(false)).len(), 0);
    let want_r =
        json_str(r#"{"type":"resize","width":390,"height":664,"device_scale_factor":2.0}"#);
    assert_eq!(chrome_sent(&ro.mob()), [want_r]);
    let bad = v.recv(SM::Binary(vec![0, 0, 0, 5, 1]));
    ntc(&bad, "MalformedMessage");
    v.mob();
    v.vis(false);
    v.vis(true);
    v.open();
    let ready = v.text(r#"{"type":"ready","read_only":false}"#);
    assert_eq!(chrome_sent(&ready)[0]["type"], "resize");
    for code in [4403, 4404, 4460] {
        let res = Harness::chrome(false).close(code, "");
        st(&res, "Failed");
        assert!(!res.iter().any(|o| matches!(o, Out::TabEnded { .. })));
    }
}
