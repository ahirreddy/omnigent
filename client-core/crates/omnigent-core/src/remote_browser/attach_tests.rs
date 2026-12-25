//! Remote browser attach state-machine tests: handshake, media framing, control handoff,
//! input coalescing, v1/v1.1 viewport/edit/touch features, reconnect/watchdog, close codes,
//! and Chrome viewer mode.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::client::test_support::json_str;
use crate::realtime::test_support::FixedJitter;
use crate::remote_browser::test_support::{fixture_bytes, fixture_json, message_text};
use crate::testing::{asserts, chk as mchk, dbg_has as chk, dbg_has_all, eqs, for_cases};
use AttachInput as In;
use AttachMode as Mode;
use AttachOutput as Out;
use ClientMessage as Msg;
use ConnectionState as State;
use SocketMessage as SM;
use TimerKind as TK;
use TransportError as TE;
use omnigent_protocol::remote_browser::{MouseButton, Quality, modifiers};
use serde::de::DeserializeOwned;
use serde_json::{Value, json};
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
        Self(
            RemoteBrowserAttach::new(AttachConfig::default(), o, FixedJitter(0)),
            1_000,
        )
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
        let mut h = Self(
            RemoteBrowserAttach::new_chrome(AttachConfig::default(), o, FixedJitter(0)),
            1_000,
        );
        h.run(In::Start);
        assert_eq!(sent(&h.open()).len(), 0);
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
        let attempt = self.attempt();
        self.run(In::Opened { attempt })
    }
    fn mob(&mut self) -> Vec<Out> {
        let viewport = Viewport {
            w: 390,
            h: 664,
            dpr: 3.0,
        };
        self.run(In::SetViewport(Some(ViewportRequest {
            viewport,
            mobile: MobileEmulation::Layout,
        })))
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
        self.recv(SM::Binary(fixture_bytes(&format!(
            "binary_frames/{name}.bin"
        ))))
    }
    fn close(&mut self, code: u16, reason: &str) -> Vec<Out> {
        let attempt = self.attempt();
        self.run(In::Ended {
            attempt,
            end: SocketEnd::Closed {
                code,
                reason: reason.into(),
            },
        })
    }
    fn fire(&mut self, outputs: &[Out], kind: TK) -> Vec<Out> {
        let (token, delay) = timer(outputs, kind).expect("timer");
        self.1 += delay;
        self.run(In::TimerFired { token })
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
fn ntc_of(outputs: &[Out]) -> &Out {
    let got: Vec<_> = outputs
        .iter()
        .filter(|o| matches!(o, Out::Notice(_)))
        .collect();
    assert_eq!(got.len(), 1, "got {got:?}");
    got[0]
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
    In::Key(parse(if is_char {
        r#"{"kind":"char","code":"KeyA","key":"a","text":"a","modifiers":0,"repeat":false}"#
    } else {
        r#"{"kind":"rawkeydown","code":"KeyA","key":"a","modifiers":0,"repeat":false}"#
    }))
}

#[test]
fn handshake_frames_and_malformed_recovery() {
    let mut h = Harness::new(Mode::Control, Some("host_1"));
    assert_eq!(h.run(In::SetVisible { visible: false }).len(), 0);
    let started = h.run(In::Start);
    let open = sent(&h.open());
    let hello = h.host("hello");
    for name in ["control_handoff", "viewport", "nav", "cursor", "text_input"] {
        assert!(h.host(name).contains(&Out::TabChanged), "{name}");
    }
    let idr = h.frame("h264_idr");
    dbg_has_all! {
        started[1] => "slice_key: Some(\"host_1\")";
        open => "ClientHello { protocol: 1|mode: Control|visible: false|\"selection\"";
        state(&hello).unwrap() => "Attached { mode: Control }";
        ntc_of(&h.host("unknown_type")) => "UnknownMessage";
        ntc_of(&h.host("error")) => "HostError";
        sent(&h.run(In::RequestKeyframe { reason: KeyframeReason::Flush })) => "[KeyframeRequest { reason: Flush }]";
        ntc_of(&h.run(In::Resize(Viewport { w: 10, h: 10, dpr: 1.0 }))) => "BadViewport";
        sent(&idr) => "[Ack { seq: 1 }]";
        idr[1] => "stream_id: 7|keyframe: true|format_changed: true";
        h.frame("h264_delta")[1] => "keyframe: false";
        h.frame("h264_format_change_idr")[1] => "stream_id: 8|format_changed: true";
        h.frame("extended_header")[1] => "stream_id: 8";
        h.frame("jpeg_still")[1] => "Still { kind: Still|jpeg: [255, 216";
        h.frame("jpeg_thumbnail")[1] => "Still { kind: Thumbnail";
        ntc_of(&h.frame("unknown_kind")) => "UnknownMediaKind { kind: 200 }";
        sent(&h.frame("invalid_header_len")) => "[Ack { seq: 9 }, KeyframeRequest { reason: Gap }]";
        ntc_of(&h.frame("invalid_bad_magic")) => "BadMagic";
        ntc_of(&h.frame("h264_delta")) => "AwaitingKeyframe { stream_id: 7 }";
    }
}

#[test]
fn control_coalescing_view_gating_and_v1_1_features() {
    let mut h = Harness::opened(Mode::Control);
    h.run(In::TakeControl);
    let took = sent(&h.host("hello"));
    h.host("control_user_this");
    let m1 = sent(&h.run(In::Mouse(mouse(MouseKind::Move, 1.0)))).len();
    h.1 += 4;
    let m2 = sent(&h.run(In::Mouse(mouse(MouseKind::Move, 2.0)))).len();
    h.1 += 2;
    h.run(In::Mouse(mouse(MouseKind::Move, 3.0)));
    let msgs = sent(&h.run(key(false)));
    mchk! { &msgs[0] => Msg::Mouse(e) if (e.x - 3.0).abs() < f64::EPSILON; &msgs[1] => Msg::Key(_); }
    let dlg = sent(&h.run(In::DialogReply(parse(
        r#"{"id":"d1","accept":true,"text":"ok"}"#,
    ))));
    let bad_in = h.run(In::Mouse(mouse(MouseKind::Move, f64::NAN)));
    h.run(In::ReleaseControl);
    h.host("control_agent");
    let not_ctrl = h.run(key(false));
    let mut view = Harness::opened(Mode::View);
    view.host("hello_view_handoff");
    let ro_take = view.run(In::TakeControl);
    let mut v11 = Harness::opened(Mode::Control);
    v11.host("hello_v1_1");
    let pre_mob = sent(&v11.mob()).len();
    v11.run(In::TakeControl);
    let ctrl_res = sent(&v11.host("control_user_this"));
    let touch: TouchEvent = parse(r#"{"kind":"start","id":1,"x":10,"y":20,"modifiers":0}"#);
    let copy = EditCommand {
        op: EditOp::Copy,
        text: None,
    };
    let paste = EditCommand {
        op: EditOp::Paste,
        text: None,
    };
    let copy_sent = sent(&v11.run(In::Edit(copy.clone())));
    let touch_sent = sent(&v11.run(In::Touch(touch.clone())));
    let bad_paste = v11.run(In::Edit(paste));
    let clip = v11.host("clipboard_v1_1");
    let mut v1 = Harness::holding();
    let v1_mob = sent(&v1.mob());
    let mut hello = fixture_json("messages/host_to_client/hello_v1_1.json");
    hello["features"] = json!(["viewport_scope"]);
    let mut sc = Harness::opened(Mode::Control);
    sc.text(hello.to_string());
    sc.run(In::TakeControl);
    sc.host("control_user_this");
    dbg_has_all! {
        took => "Control { op: Take }";
        dlg => "DialogReply|\"d1\"|accept: true";
        ntc_of(&bad_in) => "InvalidInput";
        ntc_of(&not_ctrl) => "NotInControl";
        ntc_of(&ro_take) => "ReadOnly";
        ctrl_res => "Resize(|w: 390|h: 664|dpr: 3.0|Some(Control)|Some(Layout)";
        copy_sent => "[Edit(EditCommand { op: Copy";
        ntc_of(&bad_paste) => "BadPaste { bytes: 0 }";
        clip => "Clipboard { op: Copy";
        v1_mob => "Resize(|w: 390|h: 664|dpr: 3.0|scope: None|mobile: None";
        ntc_of(&v1.run(In::Edit(copy))) => "Unsupported";
        ntc_of(&v1.run(In::Touch(touch.clone()))) => "Unsupported";
        ntc_of(&sc.mob()) => "Unsupported";
    }
    eqs! {
        (m1, m2, pre_mob) => (1, 0, 0);
        sent(&view.run(In::UpdateSettings(stats_cfg(Some(Quality::High))))) => [Msg::Settings(stats_cfg(None))];
        touch_sent => [Msg::Touch(touch)];
    }
}

#[test]
fn reconnect_watchdog_close_codes_and_stop() {
    let mut h = Harness::holding();
    h.run(In::UpdateSettings(stats_cfg(None)));
    let lost = h.close(1006, "");
    h.fire(&lost, TK::Reconnect);
    h.open();
    let base = message_text("host_to_client/hello").replace(
        r#""control":{"holder":null,"owner":"agent"}"#,
        r#""control":{"holder":null,"owner":"user","user_id":"user_1"}"#,
    );
    let re_sent = sent(&h.text(base));
    let mut bud = Harness::new(Mode::Control, None);
    bud.run(In::Start);
    bud.0.config.max_reconnects = 1;
    let a1 = bud.attempt();
    let r1 = bud.run(In::ConnectFailed {
        attempt: a1,
        error: TE::Timeout {
            message: "slow".into(),
        },
    });
    bud.fire(&r1, TK::Reconnect);
    let a2 = bud.attempt();
    let exh = bud.run(In::Ended {
        attempt: a2,
        end: SocketEnd::HandshakeRejected { status: 503 },
    });
    let mut rep = Harness::new(Mode::View, Some("host_1"));
    rep.run(In::Start);
    rep.open();
    let rep1 = rep.close(4400, "wrong");
    rep.open();
    let rep2 = rep.close(4400, "wrong");
    let mut wd_h = Harness::new(Mode::Control, None);
    wd_h.run(In::Start);
    let opened = wd_h.open();
    wd_h.host("hello");
    let ping = sent(&wd_h.fire(&opened, TK::Ping));
    let (wd, delay) = timer(&opened, TK::Watchdog).unwrap();
    wd_h.1 = 1_000 + delay - 5_000;
    wd_h.host("pong");
    wd_h.1 = 1_000 + delay;
    let (wd2, rem) = timer(&wd_h.run(In::TimerFired { token: wd }), TK::Watchdog).unwrap();
    wd_h.1 += rem;
    let stalled = wd_h.run(In::TimerFired { token: wd2 });
    let mut stop = Harness::holding();
    let old = stop.attempt();
    let (tok, _) = timer(&stop.close(1006, ""), TK::Reconnect).unwrap();
    let stale_msg = stop.run(In::Message {
        attempt: old,
        message: SM::Text(message_text("host_to_client/nav")),
    });
    let stopped = stop.run(In::Stop);
    dbg_has_all! {
        state(&lost).unwrap() => "Reconnecting|failures: 1";
        re_sent => "Control { op: Take }|stats: Some(true)";
        state(&exh).unwrap() => "ReconnectBudgetExhausted|attempts: 1";
        rep1 => "slice_key: None";
        state(&rep2).unwrap() => "WrongReplica";
        ping => "[Ping { nonce: \"p1\" }]";
        state(&stalled).unwrap() => "Stalled";
    }
    asserts! { stale_msg.is_empty(); stopped.contains(&Out::CancelTimer { token: tok }); }
    eqs! {
        state(&bud.run(In::Foreground)) => Some(&State::Connecting);
        state(&stopped) => Some(&State::Stopped);
    }
}

#[test]
fn close_codes_contract_and_chrome_viewer() {
    let mut ended = Harness::holding();
    ended.host("tab_closed");
    for_cases! { (code, reason, prefix) in {
        (1000, "", "Closed { reason: ServerClosed { code: 1000");
        (1008, "authentication required", "Failed { error: AuthenticationRequired");
        (4403, "", "Failed { error: AccessDenied");
        (4426, "", "Failed { error: ProtocolUnsupported");
        (4500, "", "Failed { error: ServerError");
    } {
        let reached = format!("{:?}", state(&Harness::holding().close(code, reason)).unwrap());
        assert!(reached.starts_with(prefix), "{code}: {reached}");
    }}
    let mut mismatch = Harness::opened(Mode::Control);
    let mut v = Harness::chrome(false);
    let wd = v.0.watchdog_timer.unwrap();
    let frame = |seq: u64| {
        let hdr = json!({"seq": seq, "width": 480, "height": 360}).to_string();
        let mut b = u32::try_from(hdr.len()).unwrap().to_be_bytes().to_vec();
        b.extend_from_slice(hdr.as_bytes());
        b.extend_from_slice(&[0xff, 0xd8, 0xff, 0xd9]);
        SM::Binary(b)
    };
    let f3 = v.recv(frame(3));
    let ack = chrome_sent(&v.recv(frame(2)));
    v.1 += v.0.config.silence_timeout_ms;
    let wd_out = v.run(In::TimerFired { token: wd });
    let mut down = mouse(MouseKind::Down, 23.5);
    down.modifiers = modifiers::ALT | modifiers::SHIFT | modifiers::LEFT_BUTTON;
    let press = chrome_sent(&v.run(In::Mouse(down))).pop().unwrap();
    let mut ro = Harness::chrome(true);
    let res = Harness::chrome(false).close(4404, "");
    dbg_has_all! {
        ended.close(4404, "tab").last() => "TabEnded { reason: Some(Crashed) }";
        state(&mismatch.text(message_text("host_to_client/hello").replace(r#""protocol":1"#, r#""protocol":2"#))).unwrap() => "ProtocolUnsupported";
        ntc_of(&Harness::holding().text("{")) => "MalformedMessage";
        f3 => "ChromeFrame";
        state(&res).unwrap() => "Failed";
    }
    asserts! { wd_out.is_empty(); chrome_sent(&ro.run(key(false))).is_empty(); !res.iter().any(|o| matches!(o, Out::TabEnded { .. })); }
    eqs! {
        ack => [json_str(r#"{"type":"frame_ack","seq":2}"#)];
        json!([press["x"], press["buttons"], press["modifiers"]]) => json!([23.5, 1, 9]);
        chrome_sent(&v.run(key(true)))[0] => json_str(r#"{"type":"text","text":"a"}"#);
        chrome_sent(&ro.mob()) => [json_str(r#"{"type":"resize","width":390,"height":664,"device_scale_factor":2.0}"#)];
    }
}
