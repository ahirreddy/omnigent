//! Terminal attach state-machine tests: connect/resize, binary I/O, control frames,
//! close-code classification, reconnect/backoff/budget, wrong replica, and recorded replays.

use base64::Engine as _;
use serde_json::{Value, json};

use super::*;
use crate::realtime::test_support::FixedJitter;

struct Harness {
    machine: TerminalAttach<FixedJitter>,
    now: u64,
}

impl Harness {
    fn new(options: AttachOptions) -> Self {
        Self {
            machine: TerminalAttach::new(AttachConfig::default(), options, FixedJitter(0)),
            now: 1_000,
        }
    }

    fn interactive() -> Self {
        Self::new(AttachOptions::default())
    }

    fn run(&mut self, input: AttachInput) -> Vec<AttachOutput> {
        self.machine.handle(self.now, input)
    }

    fn attempt(&self) -> AttemptId {
        self.machine.current_attempt().expect("attempt in flight")
    }

    fn open(&mut self) -> Vec<AttachOutput> {
        let attempt = self.attempt();
        self.run(AttachInput::Opened { attempt })
    }

    fn recv(&mut self, message: SocketMessage) -> Vec<AttachOutput> {
        let attempt = self.attempt();
        self.run(AttachInput::Message { attempt, message })
    }

    fn close(&mut self, code: u16, reason: &str) -> Vec<AttachOutput> {
        let attempt = self.attempt();
        self.run(AttachInput::Ended {
            attempt,
            end: SocketEnd::Closed {
                code,
                reason: reason.to_owned(),
            },
        })
    }

    fn attached(&mut self) -> AttemptId {
        self.run(AttachInput::Start);
        self.open();
        self.attempt()
    }
}

fn state(outputs: &[AttachOutput]) -> Option<&AttachState> {
    outputs.iter().rev().find_map(|o| match o {
        AttachOutput::StateChanged { state } => Some(state),
        _ => None,
    })
}

fn timer(outputs: &[AttachOutput]) -> Option<(TimerToken, u64)> {
    outputs.iter().find_map(|o| match o {
        AttachOutput::ScheduleTimer { token, delay_ms } => Some((*token, *delay_ms)),
        _ => None,
    })
}

fn connects(outputs: &[AttachOutput]) -> Vec<&AttachOptions> {
    outputs
        .iter()
        .filter_map(|o| match o {
            AttachOutput::Connect { options, .. } => Some(options),
            _ => None,
        })
        .collect()
}

fn sent(outputs: &[AttachOutput]) -> Vec<&SocketMessage> {
    outputs
        .iter()
        .filter_map(|o| match o {
            AttachOutput::Send { message, .. } => Some(message),
            _ => None,
        })
        .collect()
}

fn resize_text(cols: u16, rows: u16) -> SocketMessage {
    ClientFrame::Resize(GridSize::new(cols, rows).unwrap()).encode()
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn attach_resize_binary_io_read_only_and_control_frames() {
    let mut h = Harness::interactive();
    assert_eq!(
        h.run(AttachInput::Resize {
            size: GridSize::new(100, 30).unwrap()
        }),
        []
    );
    assert_eq!(
        h.run(AttachInput::Input {
            bytes: b"ls".to_vec()
        }),
        [AttachOutput::InputDropped {
            len: 2,
            reason: DropReason::NotAttached
        }]
    );
    assert_eq!(
        state(&h.run(AttachInput::Start)),
        Some(&AttachState::Connecting)
    );
    let opened = h.open();
    assert_eq!(
        state(&opened),
        Some(&AttachState::Attached { read_only: false })
    );
    assert!(!opened.contains(&AttachOutput::ResetScreen));
    assert_eq!(sent(&opened), [&resize_text(100, 30)]);
    assert_eq!(
        h.run(AttachInput::Resize {
            size: GridSize::new(100, 30).unwrap()
        }),
        []
    );
    assert_eq!(
        sent(&h.run(AttachInput::Resize {
            size: GridSize::new(120, 40).unwrap()
        })),
        [&resize_text(120, 40)]
    );
    assert_eq!(
        sent(&h.run(AttachInput::Input {
            bytes: b"ls\r".to_vec()
        })),
        [&SocketMessage::Binary(b"ls\r".to_vec())]
    );
    assert_eq!(h.run(AttachInput::Start), []);

    assert_eq!(
        h.recv(SocketMessage::Binary(b"\x1b[31mhi".to_vec())),
        [AttachOutput::Output {
            bytes: b"\x1b[31mhi".to_vec()
        }]
    );
    assert_eq!(
        h.recv(SocketMessage::Text(
            json!({"type": "tmux-replies", "queries": ["da1"]}).to_string()
        )),
        [AttachOutput::TmuxReplies {
            queries: vec!["da1".into()]
        }]
    );
    assert_eq!(
        h.recv(SocketMessage::Text(
            json!({"type": "clipboard-write", "encoding": "base64", "data": "aGk="}).to_string()
        )),
        [AttachOutput::ClipboardWrite {
            data: b"hi".to_vec()
        }]
    );
    assert!(matches!(
        h.recv(SocketMessage::Text("{bad".into())).as_slice(),
        [AttachOutput::FrameRejected { .. }]
    ));
    assert!(
        matches!(h.recv(SocketMessage::Text(json!({"type": "later"}).to_string())).as_slice(), [AttachOutput::UnknownFrame { frame_type, .. }] if frame_type == "later")
    );

    let mut ro = Harness::new(AttachOptions {
        read_only: true,
        slice_key: None,
    });
    ro.attached();
    assert_eq!(
        ro.run(AttachInput::Input {
            bytes: b"x".to_vec()
        }),
        [AttachOutput::InputDropped {
            len: 1,
            reason: DropReason::ReadOnly
        }]
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn close_codes_auth_server_and_contract_failures_classify_accurately() {
    let mut ended = Harness::interactive();
    ended.attached();
    assert!(matches!(
        state(&ended.close(4404, "ended")),
        Some(AttachState::Closed {
            reason: ClosedReason::TerminalEnded { .. }
        })
    ));
    let mut detached = Harness::interactive();
    detached.attached();
    assert!(matches!(
        state(&detached.close(4405, "detached")),
        Some(AttachState::Closed {
            reason: ClosedReason::Detached { .. }
        })
    ));
    for code in [1001, 1006, 1012, 1013] {
        let mut h = Harness::interactive();
        h.attached();
        assert!(matches!(
            state(&h.close(code, "")),
            Some(AttachState::Reconnecting { .. })
        ));
    }
    for code in [1000, 4999] {
        let mut h = Harness::interactive();
        h.attached();
        assert!(matches!(
            state(&h.close(code, "bye")),
            Some(AttachState::Closed {
                reason: ClosedReason::ServerClosed { .. }
            })
        ));
    }

    for (end, sign_in) in [
        (SocketEnd::HandshakeRejected { status: 401 }, true),
        (SocketEnd::HandshakeRejected { status: 403 }, false),
        (
            SocketEnd::Closed {
                code: 1008,
                reason: "authentication required".into(),
            },
            true,
        ),
        (
            SocketEnd::Closed {
                code: 1008,
                reason: "not authorized".into(),
            },
            false,
        ),
        (
            SocketEnd::Failed(ConnectionFailure::AuthenticationRequired {
                message: "challenge".into(),
            }),
            true,
        ),
    ] {
        let mut h = Harness::interactive();
        h.run(AttachInput::Start);
        let a = h.attempt();
        let ended = h.run(AttachInput::Ended { attempt: a, end });
        let Some(AttachState::Failed { error }) = state(&ended) else {
            panic!()
        };
        assert_eq!(error.requires_sign_in(), sign_in);
        assert_eq!(h.run(AttachInput::Opened { attempt: a }), []);
    }

    let mut srv = Harness::interactive();
    srv.attached();
    assert!(matches!(
        state(&srv.close(4500, "proxy")),
        Some(AttachState::Failed {
            error: AttachFailure::ServerError { .. }
        })
    ));

    let mut contract = Harness::interactive();
    contract.run(AttachInput::Start);
    assert!(matches!(
        state(&contract.recv(SocketMessage::Binary(b"early".to_vec()))),
        Some(AttachState::Failed {
            error: AttachFailure::Unrecoverable(LinkError::HostContract { .. })
        })
    ));
    let mut tls = Harness::interactive();
    tls.run(AttachInput::Start);
    let a = tls.attempt();
    assert!(matches!(
        state(&tls.run(AttachInput::ConnectFailed {
            attempt: a,
            error: TransportError::Tls {
                message: "cert".into()
            }
        })),
        Some(AttachState::Failed {
            error: AttachFailure::Unrecoverable(_)
        })
    ));
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn reconnect_backoff_screen_reset_budget_wrong_replica_and_stop() {
    let mut h = Harness::interactive();
    h.run(AttachInput::Resize {
        size: GridSize::new(80, 24).unwrap(),
    });
    h.attached();
    let lost = h.close(1006, "");
    let (tok, delay) = timer(&lost).unwrap();
    assert_eq!(delay, 250);
    h.now += delay;
    h.run(AttachInput::TimerFired { token: tok });
    let reopened = h.open();
    let reset_pos = reopened
        .iter()
        .position(|o| o == &AttachOutput::ResetScreen)
        .unwrap();
    let send_pos = reopened
        .iter()
        .position(|o| matches!(o, AttachOutput::Send { .. }))
        .unwrap();
    assert!(reset_pos < send_pos && sent(&reopened) == [&resize_text(80, 24)]);

    // Healthy attach redials immediately, then consecutive failures ramp backoff.
    h.now += 30_000;
    let instant = h.close(1001, "going away");
    assert_eq!(connects(&instant).len(), 1);
    let mut delays = Vec::new();
    for _ in 0..8 {
        let a = h.attempt();
        let out = h.run(AttachInput::ConnectFailed {
            attempt: a,
            error: TransportError::Offline {
                message: "refused".into(),
            },
        });
        let (t, d) = timer(&out).unwrap();
        delays.push(d);
        h.now += d;
        h.run(AttachInput::TimerFired { token: t });
    }
    assert_eq!(
        delays,
        [250, 500, 1_000, 2_000, 4_000, 8_000, 15_000, 15_000]
    );

    // Foreground skips pending backoff and resets exhausted budget.
    let mut fg = Harness::interactive();
    fg.attached();
    let lost = fg.close(1006, "");
    let (t, _) = timer(&lost).unwrap();
    assert_eq!(
        fg.run(AttachInput::Foreground).first(),
        Some(&AttachOutput::CancelTimer { token: t })
    );
    assert_eq!(fg.run(AttachInput::TimerFired { token: t }), []);

    // Wrong replica redials once without slice_key, then fails.
    let mut rep = Harness::new(AttachOptions {
        read_only: false,
        slice_key: Some("host_1".into()),
    });
    rep.attached();
    assert_eq!(connects(&rep.close(4400, "wrong"))[0].slice_key, None);
    rep.open();
    assert_eq!(
        state(&rep.close(4400, "wrong")),
        Some(&AttachState::Failed {
            error: AttachFailure::WrongReplica
        })
    );

    // Send failure reconnects; stop closes cleanly and ignores late traffic.
    let mut stop = Harness::interactive();
    let a = stop.attached();
    assert!(matches!(
        state(&stop.run(AttachInput::SendFailed {
            attempt: a,
            error: TransportError::Other {
                message: "pipe".into()
            }
        })),
        Some(AttachState::Reconnecting { .. })
    ));
    let closed = stop.run(AttachInput::Stop);
    assert_eq!(state(&closed), Some(&AttachState::Stopped));
    assert_eq!(
        stop.run(AttachInput::Message {
            attempt: a,
            message: SocketMessage::Binary(b"late".to_vec())
        }),
        []
    );
}

fn decode_transcript_message(line: &Value, name: &str) -> SocketMessage {
    match line["kind"].as_str() {
        Some("binary") => SocketMessage::Binary(
            base64::engine::general_purpose::STANDARD
                .decode(line["base64"].as_str().unwrap())
                .unwrap(),
        ),
        Some("text") => SocketMessage::Text(line["text"].as_str().unwrap().to_owned()),
        other => panic!("{name}: {other:?}"),
    }
}

fn close_label(st: Option<&AttachState>, name: &str) -> &'static str {
    match st {
        Some(AttachState::Closed {
            reason: ClosedReason::TerminalEnded { .. },
        }) => "terminal_ended",
        Some(AttachState::Closed {
            reason: ClosedReason::Detached { .. },
        }) => "detached",
        Some(AttachState::Closed { .. }) => "server_closed",
        Some(AttachState::Reconnecting { .. }) => "reconnecting",
        Some(AttachState::Failed { .. }) => "failed",
        other => panic!("{name}: {other:?}"),
    }
}

fn replay(name: &str, expect_output: bool) {
    let path = format!(
        "{}/../../fixtures/terminal/{name}",
        env!("CARGO_MANIFEST_DIR")
    );
    let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{path}: {e}"));
    let mut h = Harness::interactive();
    h.attached();
    let mut saw_output = false;
    for raw in text.lines().filter(|l| !l.trim().is_empty()) {
        let line: Value = serde_json::from_str(raw).unwrap();
        match line["direction"].as_str() {
            Some("send") => match decode_transcript_message(&line, name) {
                SocketMessage::Binary(bytes) => {
                    assert_eq!(
                        sent(&h.run(AttachInput::Input {
                            bytes: bytes.clone()
                        })),
                        [&SocketMessage::Binary(bytes)]
                    );
                }
                SocketMessage::Text(frame_text) => {
                    let v: Value = serde_json::from_str(&frame_text).unwrap();
                    let size = GridSize::new(
                        u16::try_from(v["cols"].as_u64().unwrap()).unwrap(),
                        u16::try_from(v["rows"].as_u64().unwrap()).unwrap(),
                    )
                    .unwrap();
                    let resized = h.run(AttachInput::Resize { size });
                    let [SocketMessage::Text(out)] = sent(&resized).as_slice() else {
                        panic!()
                    };
                    assert_eq!(serde_json::from_str::<Value>(out).unwrap(), v);
                }
            },
            Some("recv") => {
                let m = decode_transcript_message(&line, name);
                let out = h.recv(m.clone());
                match m {
                    SocketMessage::Binary(bytes) => {
                        saw_output = true;
                        assert_eq!(out, [AttachOutput::Output { bytes }]);
                    }
                    SocketMessage::Text(_) => assert!(matches!(
                        out.as_slice(),
                        [AttachOutput::TmuxReplies { .. } | AttachOutput::ClipboardWrite { .. }]
                    )),
                }
            }
            Some("close") => {
                let code = u16::try_from(line["code"].as_u64().unwrap()).unwrap();
                let out = h.close(code, line["reason"].as_str().unwrap_or_default());
                assert_eq!(
                    close_label(state(&out), name),
                    line["expect"].as_str().unwrap(),
                    "{name}"
                );
            }
            other => panic!("{name}: {other:?}"),
        }
    }
    assert_eq!(saw_output, expect_output, "{name}");
}

#[test]
fn replays_all_recorded_terminal_transcripts() {
    for (name, expect_output) in [
        ("recorded-attach-shell-echo.jsonl", true),
        ("recorded-attach-exit.jsonl", true),
        ("recorded-attach-repl-tui.jsonl", true),
        ("recorded-attach-missing.jsonl", false),
    ] {
        replay(name, expect_output);
    }
}
