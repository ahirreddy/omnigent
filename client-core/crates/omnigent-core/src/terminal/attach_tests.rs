//! Terminal attach state-machine tests: connect/resize, binary I/O, control frames,
//! close-code classification, reconnect/backoff/budget, wrong replica, and recorded replays.

use std::fmt::Debug;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as B64;
use serde_json::Value;

use super::*;
use crate::client::test_support::{fixture_lines, json_str};
use crate::realtime::test_support::FixedJitter;
use AttachInput as In;
use AttachOutput as Out;
use AttachState as State;
use SocketMessage as SM;
use TransportError as TE;

struct Harness(TerminalAttach<FixedJitter>, u64);

impl Harness {
    fn new(read_only: bool, slice: Option<&str>) -> Self {
        let slice_key = slice.map(str::to_owned);
        let o = AttachOptions {
            read_only,
            slice_key,
        };
        let m = TerminalAttach::new(AttachConfig::default(), o, FixedJitter(0));
        Self(m, 1_000)
    }

    fn started() -> Self {
        let mut h = Self::new(false, None);
        h.run(In::Start);
        h
    }

    fn ready() -> Self {
        let mut h = Self::new(false, None);
        h.attached();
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

    fn resize(&mut self, cols: u16, rows: u16) -> Vec<Out> {
        let size = GridSize::new(cols, rows).unwrap();
        self.run(In::Resize { size })
    }

    fn input(&mut self, bytes: &[u8]) -> Vec<Out> {
        let bytes = bytes.to_vec();
        self.run(In::Input { bytes })
    }

    fn recv(&mut self, message: SM) -> Vec<Out> {
        let attempt = self.attempt();
        self.run(In::Message { attempt, message })
    }

    fn text(&mut self, body: &str) -> Vec<Out> {
        self.recv(SM::Text(body.to_owned()))
    }

    fn fail(&mut self, error: TE) -> Vec<Out> {
        let attempt = self.attempt();
        self.run(In::ConnectFailed { attempt, error })
    }

    fn close(&mut self, code: u16, reason: &str) -> Vec<Out> {
        let reason = reason.to_owned();
        self.end(SocketEnd::Closed { code, reason })
    }

    fn end(&mut self, end: SocketEnd) -> Vec<Out> {
        let attempt = self.attempt();
        self.run(In::Ended { attempt, end })
    }

    fn fire(&mut self, outputs: &[Out]) -> u64 {
        let (token, delay) = timer(outputs).expect("timer");
        self.1 += delay;
        self.run(In::TimerFired { token });
        delay
    }

    fn attached(&mut self) -> AttemptId {
        self.run(In::Start);
        self.open();
        self.attempt()
    }
}

fn chk(val: &impl Debug, wants: &str) {
    let text = format!("{val:?}");
    for want in wants.split('|') {
        assert!(text.contains(want), "got {text}, missing {want}");
    }
}

fn state(outputs: &[Out]) -> Option<&State> {
    outputs.iter().rev().find_map(|o| match o {
        Out::StateChanged { state } => Some(state),
        _ => None,
    })
}

fn st(outputs: &[Out], wants: &str) {
    chk(&state(outputs).expect("state"), wants);
}

fn timer(outputs: &[Out]) -> Option<(TimerToken, u64)> {
    outputs.iter().find_map(|o| match o {
        Out::ScheduleTimer { token, delay_ms } => Some((*token, *delay_ms)),
        _ => None,
    })
}

fn sent(outputs: &[Out]) -> Vec<&SM> {
    outputs
        .iter()
        .filter_map(|o| match o {
            Out::Send { message, .. } => Some(message),
            _ => None,
        })
        .collect()
}

fn resize_text(cols: u16, rows: u16) -> SM {
    ClientFrame::Resize(GridSize::new(cols, rows).unwrap()).encode()
}

#[test]
fn attach_resize_binary_io_read_only_and_control_frames() {
    let mut h = Harness::new(false, None);
    assert_eq!(h.resize(100, 30), []);
    chk(&h.input(b"ls"), "InputDropped|len: 2|NotAttached");
    assert_eq!(state(&h.run(In::Start)), Some(&State::Connecting));
    let opened = h.open();
    st(&opened, "Attached { read_only: false }");
    assert!(!opened.contains(&Out::ResetScreen));
    assert_eq!(sent(&opened), [&resize_text(100, 30)]);
    assert_eq!(h.resize(100, 30), []);
    assert_eq!(sent(&h.resize(120, 40)), [&resize_text(120, 40)]);
    let ls = h.input(b"ls\r");
    assert_eq!(sent(&ls), [&SM::Binary(b"ls\r".to_vec())]);
    assert_eq!(h.run(In::Start), []);
    let hi = b"\x1b[31mhi".to_vec();
    let got_bin = h.recv(SM::Binary(hi.clone()));
    assert_eq!(got_bin, [Out::Output { bytes: hi }]);
    let tmux = h.text(r#"{"type":"tmux-replies","queries":["da1"]}"#);
    chk(&tmux, "TmuxReplies { queries: [\"da1\"] }");
    let clip = h.text(r#"{"type":"clipboard-write","encoding":"base64","data":"aGk="}"#);
    chk(&clip, "ClipboardWrite { data: [104, 105] }");
    chk(&h.text("{bad"), "FrameRejected");
    chk(&h.text(r#"{"type":"later"}"#), "UnknownFrame|\"later\"");
    let mut ro = Harness::new(true, None);
    ro.attached();
    chk(&ro.input(b"x"), "InputDropped|len: 1|ReadOnly");
}

#[test]
fn close_codes_auth_server_and_contract_failures_classify_accurately() {
    for (code, reason, expected) in [
        (4404, "ended", "terminal_ended"),
        (4405, "detached", "detached"),
        (1001, "", "reconnecting"),
        (1006, "", "reconnecting"),
        (1012, "", "reconnecting"),
        (1013, "", "reconnecting"),
        (1000, "bye", "server_closed"),
        (4999, "bye", "server_closed"),
    ] {
        let out = Harness::ready().close(code, reason);
        assert_eq!(close_label(state(&out), "close"), expected, "{code}");
    }
    st(&Harness::ready().close(4500, "proxy"), "ServerError");
    for (code, reason, sign_in) in [
        (401, "", true),
        (403, "", false),
        (1008, "authentication required", true),
        (1008, "not authorized", false),
        (0, "challenge", true),
    ] {
        let mut h = Harness::started();
        let a = h.attempt();
        let message = reason.into();
        let out = match code {
            1008 => h.close(code, reason),
            401 | 403 => h.end(SocketEnd::HandshakeRejected { status: code }),
            _ => h.end(SocketEnd::Failed(
                ConnectionFailure::AuthenticationRequired { message },
            )),
        };
        let Some(State::Failed { error }) = state(&out) else {
            panic!()
        };
        assert_eq!(error.requires_sign_in(), sign_in);
        assert_eq!(h.run(In::Opened { attempt: a }), []);
    }
    let early = Harness::started().recv(SM::Binary(b"early".to_vec()));
    st(&early, "HostContract");
    let message = "cert".into();
    st(
        &Harness::started().fail(TE::Tls { message }),
        "Unrecoverable",
    );
}

#[test]
fn reconnect_backoff_screen_reset_budget_wrong_replica_and_stop() {
    let mut h = Harness::new(false, None);
    h.resize(80, 24);
    h.attached();
    let lost = h.close(1006, "");
    assert_eq!(h.fire(&lost), 250);
    let re = h.open();
    let r_pos = re.iter().position(|o| *o == Out::ResetScreen).unwrap();
    let s_pos = re
        .iter()
        .position(|o| matches!(o, Out::Send { .. }))
        .unwrap();
    assert!(r_pos < s_pos && sent(&re) == [&resize_text(80, 24)]);
    h.1 += 30_000;
    chk(&h.close(1001, "going away"), "Connect {");
    let mut delays = Vec::new();
    for _ in 0..8 {
        let message = "refused".into();
        let out = h.fail(TE::Offline { message });
        delays.push(h.fire(&out));
    }
    let want = [250, 500, 1_000, 2_000, 4_000, 8_000, 15_000, 15_000];
    assert_eq!(delays, want);
    let mut bud = Harness::started();
    bud.0.config.max_reconnects = 1;
    let t_err = || TE::Timeout {
        message: "slow".into(),
    };
    let r1 = bud.fail(t_err());
    bud.fire(&r1);
    st(&bud.fail(t_err()), "ReconnectBudgetExhausted|attempts: 1");
    assert_eq!(state(&bud.run(In::Foreground)), Some(&State::Connecting));
    let mut fg = Harness::ready();
    let (token, _) = timer(&fg.close(1006, "")).unwrap();
    let f = fg.run(In::Foreground);
    assert_eq!(f[0], Out::CancelTimer { token });
    assert_eq!(fg.run(In::TimerFired { token }), []);
    let mut rep = Harness::new(false, Some("host_1"));
    rep.attached();
    chk(&rep.close(4400, "wrong"), "Connect {|slice_key: None");
    rep.open();
    st(&rep.close(4400, "wrong"), "WrongReplica");
    let mut stop = Harness::new(false, None);
    let a = stop.attached();
    let error = TE::Other {
        message: "pipe".into(),
    };
    let sf = stop.run(In::SendFailed { attempt: a, error });
    st(&sf, "Reconnecting");
    assert_eq!(state(&stop.run(In::Stop)), Some(&State::Stopped));
    let late = stop.run(In::Message {
        attempt: a,
        message: SM::Binary(b"late".to_vec()),
    });
    assert_eq!(late, []);
}

fn decode_msg(line: &Value, name: &str) -> SM {
    match line["kind"].as_str() {
        Some("binary") => SM::Binary(B64.decode(line["base64"].as_str().unwrap()).unwrap()),
        Some("text") => SM::Text(line["text"].as_str().unwrap().to_owned()),
        other => panic!("{name}: {other:?}"),
    }
}

fn close_label(st: Option<&State>, name: &str) -> &'static str {
    match st {
        Some(State::Closed { reason }) => match reason {
            ClosedReason::TerminalEnded { .. } => "terminal_ended",
            ClosedReason::Detached { .. } => "detached",
            ClosedReason::ServerClosed { .. } => "server_closed",
        },
        Some(State::Reconnecting { .. }) => "reconnecting",
        Some(State::Failed { .. }) => "failed",
        other => panic!("{name}: {other:?}"),
    }
}

#[test]
fn replays_all_recorded_terminal_transcripts() {
    for (name, expect_output) in [
        ("recorded-attach-shell-echo.jsonl", true),
        ("recorded-attach-exit.jsonl", true),
        ("recorded-attach-repl-tui.jsonl", true),
        ("recorded-attach-missing.jsonl", false),
    ] {
        let mut harness = Harness::ready();
        let mut saw_output = false;
        for line in fixture_lines(&format!("terminal/{name}")) {
            match line["direction"].as_str() {
                Some("send") => match decode_msg(&line, name) {
                    SM::Binary(bytes) => {
                        assert_eq!(sent(&harness.input(&bytes)), [&SM::Binary(bytes)]);
                    }
                    SM::Text(txt) => {
                        let val = json_str(&txt);
                        let cols = u16::try_from(val["cols"].as_u64().unwrap()).unwrap();
                        let rows = u16::try_from(val["rows"].as_u64().unwrap()).unwrap();
                        let out = harness.resize(cols, rows);
                        let [SM::Text(sent_txt)] = sent(&out).as_slice() else {
                            panic!()
                        };
                        assert_eq!(json_str(sent_txt), val);
                    }
                },
                Some("recv") => {
                    let msg = decode_msg(&line, name);
                    let out = harness.recv(msg.clone());
                    match msg {
                        SM::Binary(bytes) => {
                            saw_output = true;
                            assert_eq!(out, [Out::Output { bytes }]);
                        }
                        SM::Text(_) => {
                            let dbg = format!("{out:?}");
                            let ok = dbg.contains("TmuxReplies") || dbg.contains("ClipboardWrite");
                            assert!(ok, "{dbg}");
                        }
                    }
                }
                Some("close") => {
                    let code = u16::try_from(line["code"].as_u64().unwrap()).unwrap();
                    let out = harness.close(code, line["reason"].as_str().unwrap_or_default());
                    let got = close_label(state(&out), name);
                    assert_eq!(got, line["expect"].as_str().unwrap(), "{name}");
                }
                other => panic!("{name}: {other:?}"),
            }
        }
        assert_eq!(saw_output, expect_output, "{name}");
    }
}
