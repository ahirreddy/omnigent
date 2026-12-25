//! Terminal attach state-machine tests: connect/resize, binary I/O, control frames,
//! close-code classification, reconnect/backoff/budget, wrong replica, and recorded replays.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::client::test_support::{fixture_lines, json_str};
use crate::realtime::test_support::FixedJitter;
use crate::testing::{asserts, eqs, for_cases};
use AttachInput as In;
use AttachOutput as Out;
use AttachState as State;
use SocketMessage as SM;
use TransportError as TE;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as B64;
use serde_json::Value;
use std::fmt::Debug;
struct Harness(TerminalAttach<FixedJitter>, u64);
impl Harness {
    fn new(read_only: bool, slice: Option<&str>) -> Self {
        let o = AttachOptions {
            read_only,
            slice_key: slice.map(str::to_owned),
        };
        Self(
            TerminalAttach::new(AttachConfig::default(), o, FixedJitter(0)),
            1_000,
        )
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
        self.0.current_attempt().expect("attempt")
    }
    fn open(&mut self) -> Vec<Out> {
        let attempt = self.attempt();
        self.run(In::Opened { attempt })
    }
    fn resize(&mut self, cols: u16, rows: u16) -> Vec<Out> {
        self.run(In::Resize {
            size: GridSize::new(cols, rows).unwrap(),
        })
    }
    fn input(&mut self, bytes: &[u8]) -> Vec<Out> {
        self.run(In::Input {
            bytes: bytes.to_vec(),
        })
    }
    fn recv(&mut self, message: SM) -> Vec<Out> {
        let attempt = self.attempt();
        self.run(In::Message { attempt, message })
    }
    fn fail(&mut self, error: TE) -> Vec<Out> {
        let attempt = self.attempt();
        self.run(In::ConnectFailed { attempt, error })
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
fn attach_io_control_frames_and_auth_failures() {
    let mut h = Harness::new(false, None);
    let pre_rsz = h.resize(100, 30);
    chk(&h.input(b"ls"), "InputDropped|len: 2|NotAttached");
    let st_start = h.run(In::Start);
    let opened = h.open();
    st(&opened, "Attached { read_only: false }");
    let same_rsz = h.resize(100, 30);
    let rsz120 = h.resize(120, 40);
    let hi = b"\x1b[31mhi".to_vec();
    let bin_out = h.recv(SM::Binary(hi.clone()));
    chk(
        &h.recv(SM::Text(
            r#"{"type":"tmux-replies","queries":["da1"]}"#.into(),
        )),
        "TmuxReplies { queries: [\"da1\"] }",
    );
    chk(
        &h.recv(SM::Text(
            r#"{"type":"clipboard-write","encoding":"base64","data":"aGk="}"#.into(),
        )),
        "ClipboardWrite { data: [104, 105] }",
    );
    chk(&h.recv(SM::Text("{bad".into())), "FrameRejected");
    chk(
        &h.recv(SM::Text(r#"{"type":"later"}"#.into())),
        "UnknownFrame|\"later\"",
    );
    let mut ro = Harness::new(true, None);
    ro.attached();
    chk(&ro.input(b"x"), "InputDropped|len: 1|ReadOnly");
    st(&Harness::ready().close(4500, "proxy"), "ServerError");
    for_cases! { (code, reason, sign_in) in {
        (401, "", true); (403, "", false);
        (1008, "authentication required", true); (1008, "not authorized", false);
    } {
        let mut c = Harness::new(false, None);
        c.run(In::Start);
        let a = c.attempt();
        let out = if code == 1008 { c.close(code, reason) } else { c.run(In::Ended { attempt: a, end: SocketEnd::HandshakeRejected { status: code } }) };
        let Some(State::Failed { error }) = state(&out) else { panic!() };
        assert_eq!(error.requires_sign_in(), sign_in);
    }}
    let mut early = Harness::new(false, None);
    early.run(In::Start);
    st(&early.recv(SM::Binary(b"early".to_vec())), "HostContract");
    st(
        &early.fail(TE::Tls {
            message: "cert".into(),
        }),
        "Unrecoverable",
    );
    asserts! { pre_rsz.is_empty(); same_rsz.is_empty(); !opened.contains(&Out::ResetScreen); }
    eqs! {
        state(&st_start) => Some(&State::Connecting);
        sent(&opened) => [&resize_text(100, 30)];
        sent(&rsz120) => [&resize_text(120, 40)];
        bin_out => [Out::Output { bytes: hi }];
    }
}

#[test]
fn reconnect_backoff_budget_wrong_replica_and_stop() {
    let mut h = Harness::new(false, None);
    h.resize(80, 24);
    h.attached();
    let lost = h.close(1006, "");
    let d0 = h.fire(&lost);
    let re = h.open();
    let r_pos = re.iter().position(|o| *o == Out::ResetScreen).unwrap();
    let s_pos = re
        .iter()
        .position(|o| matches!(o, Out::Send { .. }))
        .unwrap();
    h.1 += 30_000;
    chk(&h.close(1001, "going away"), "Connect {");
    let delays: Vec<_> = (0..8)
        .map(|_| {
            let out = h.fail(TE::Offline {
                message: "refused".into(),
            });
            h.fire(&out)
        })
        .collect();
    let mut bud = Harness::new(false, None);
    bud.run(In::Start);
    bud.0.config.max_reconnects = 1;
    let r1 = bud.fail(TE::Timeout {
        message: "slow".into(),
    });
    bud.fire(&r1);
    st(
        &bud.fail(TE::Timeout {
            message: "slow".into(),
        }),
        "ReconnectBudgetExhausted|attempts: 1",
    );
    let mut rep = Harness::new(false, Some("host_1"));
    rep.attached();
    chk(&rep.close(4400, "wrong"), "Connect {|slice_key: None");
    rep.open();
    st(&rep.close(4400, "wrong"), "WrongReplica");
    let mut stop = Harness::new(false, None);
    let a = stop.attached();
    st(
        &stop.run(In::SendFailed {
            attempt: a,
            error: TE::Other {
                message: "pipe".into(),
            },
        }),
        "Reconnecting",
    );
    let stopped = stop.run(In::Stop);
    let late = stop.run(In::Message {
        attempt: a,
        message: SM::Binary(b"late".to_vec()),
    });
    asserts! { r_pos < s_pos; late.is_empty(); }
    eqs! {
        (d0, delays) => (250, vec![250, 500, 1_000, 2_000, 4_000, 8_000, 15_000, 15_000]);
        sent(&re) => [&resize_text(80, 24)];
        (state(&bud.run(In::Foreground)), state(&stopped)) => (Some(&State::Connecting), Some(&State::Stopped));
    }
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
        Some(State::Closed {
            reason: ClosedReason::TerminalEnded { .. },
        }) => "terminal_ended",
        Some(State::Closed {
            reason: ClosedReason::Detached { .. },
        }) => "detached",
        Some(State::Closed {
            reason: ClosedReason::ServerClosed { .. },
        }) => "server_closed",
        Some(State::Reconnecting { .. }) => "reconnecting",
        Some(State::Failed { .. }) => "failed",
        other => panic!("{name}: {other:?}"),
    }
}

#[test]
fn replays_all_recorded_terminal_transcripts() {
    for_cases! { (name, expect_output) in {
        ("recorded-attach-shell-echo.jsonl", true); ("recorded-attach-exit.jsonl", true);
        ("recorded-attach-repl-tui.jsonl", true); ("recorded-attach-missing.jsonl", false);
    } {
        let (mut harness, mut saw_output) = (Harness::ready(), false);
        for line in fixture_lines(&format!("terminal/{name}")) {
            match line["direction"].as_str() {
                Some("send") => match decode_msg(&line, name) {
                    SM::Binary(bytes) => assert_eq!(sent(&harness.input(&bytes)), [&SM::Binary(bytes)]),
                    SM::Text(txt) => {
                        let val = json_str(&txt);
                        let (cols, rows) = (u16::try_from(val["cols"].as_u64().unwrap()).unwrap(), u16::try_from(val["rows"].as_u64().unwrap()).unwrap());
                        let out = harness.resize(cols, rows);
                        let [SM::Text(sent_txt)] = sent(&out).as_slice() else { panic!() };
                        assert_eq!(json_str(sent_txt), val);
                    }
                },
                Some("recv") => {
                    let msg = decode_msg(&line, name);
                    let out = harness.recv(msg.clone());
                    match msg {
                        SM::Binary(bytes) => { saw_output = true; assert_eq!(out, [Out::Output { bytes }]); }
                        SM::Text(_) => { let dbg = format!("{out:?}"); assert!(dbg.contains("TmuxReplies") || dbg.contains("ClipboardWrite"), "{dbg}"); }
                    }
                }
                Some("close") => {
                    let code = u16::try_from(line["code"].as_u64().unwrap()).unwrap();
                    let out = harness.close(code, line["reason"].as_str().unwrap_or_default());
                    assert_eq!(close_label(state(&out), name), line["expect"].as_str().unwrap(), "{name}");
                }
                other => panic!("{name}: {other:?}"),
            }
        }
        assert_eq!(saw_output, expect_output, "{name}");
    }}
}
