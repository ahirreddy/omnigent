//! Remote browser attach state-machine tests: handshake, media framing, control handoff,
//! input coalescing, v1/v1.1 viewport/edit/touch features, reconnect/watchdog, close codes,
//! and Chrome viewer mode.

use omnigent_protocol::remote_browser::{
    ControlOp, ImeOp, KeyKind, MouseButton, NavOp, Quality, TextRange, TouchKind, modifiers,
};

use super::super::input::InputError;
use super::*;
use crate::realtime::test_support::FixedJitter;
use crate::remote_browser::test_support::{fixture_bytes, fixture_json, message_text};

struct Harness {
    machine: RemoteBrowserAttach<FixedJitter>,
    now: u64,
}

fn options(mode: AttachMode, slice_key: Option<&str>) -> AttachOptions {
    AttachOptions {
        mode,
        slice_key: slice_key.map(str::to_owned),
    }
}

impl Harness {
    fn new(options: AttachOptions) -> Self {
        Self {
            machine: RemoteBrowserAttach::new(AttachConfig::default(), options, FixedJitter(0)),
            now: 1_000,
        }
    }

    fn control() -> Self {
        Self::new(options(AttachMode::Control, None))
    }

    fn budgeted(max_reconnects: u32) -> Self {
        let mut h = Self {
            machine: RemoteBrowserAttach::new(
                AttachConfig {
                    max_reconnects,
                    ..AttachConfig::default()
                },
                options(AttachMode::Control, None),
                FixedJitter(0),
            ),
            now: 1_000,
        };
        h.run(AttachInput::Start);
        h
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

    fn host(&mut self, name: &str) -> Vec<AttachOutput> {
        self.recv(SocketMessage::Text(message_text(&format!(
            "host_to_client/{name}"
        ))))
    }

    fn frame(&mut self, name: &str) -> Vec<AttachOutput> {
        self.recv(SocketMessage::Binary(fixture_bytes(&format!(
            "binary_frames/{name}.bin"
        ))))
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

    fn attached() -> Self {
        let mut h = Self::control();
        h.run(AttachInput::Start);
        h.open();
        h.host("hello");
        h
    }

    fn holding_control() -> Self {
        let mut h = Self::attached();
        h.run(AttachInput::TakeControl);
        h.host("control_user_this");
        h
    }

    fn fire(&mut self, outputs: &[AttachOutput], kind: TimerKind) -> Vec<AttachOutput> {
        let (token, delay) = timer(outputs, kind).expect("timer");
        self.now += delay;
        self.run(AttachInput::TimerFired { token })
    }
}

fn timer(outputs: &[AttachOutput], kind: TimerKind) -> Option<(TimerToken, u64)> {
    outputs.iter().find_map(|o| match o {
        AttachOutput::ScheduleTimer { token, delay_ms } if token.kind == kind => {
            Some((*token, *delay_ms))
        }
        _ => None,
    })
}

fn state(outputs: &[AttachOutput]) -> Option<&ConnectionState> {
    outputs.iter().rev().find_map(|o| match o {
        AttachOutput::ConnectionChanged { state } => Some(state),
        _ => None,
    })
}

fn sent(outputs: &[AttachOutput]) -> Vec<ClientMessage> {
    outputs
        .iter()
        .filter_map(|o| match o {
            AttachOutput::Send {
                message: SocketMessage::Text(text),
                ..
            } => Some(ClientMessage::decode(text).unwrap()),
            _ => None,
        })
        .collect()
}

fn resizes(outputs: &[AttachOutput]) -> Vec<ResizeRequest> {
    sent(outputs)
        .into_iter()
        .filter_map(|m| match m {
            ClientMessage::Resize(r) => Some(r),
            _ => None,
        })
        .collect()
}

fn notices(outputs: &[AttachOutput]) -> Vec<&Notice> {
    outputs
        .iter()
        .filter_map(|o| match o {
            AttachOutput::Notice(n) => Some(n),
            _ => None,
        })
        .collect()
}

fn mouse(kind: MouseKind, x: f64) -> MouseEvent {
    let discrete = matches!(kind, MouseKind::Down | MouseKind::Up);
    MouseEvent {
        kind,
        x,
        y: 10.0,
        button: discrete.then_some(MouseButton::Left),
        clicks: discrete.then_some(1),
        modifiers: 0,
        dx: None,
        dy: None,
    }
}

fn key(kind: KeyKind) -> KeyEvent {
    let text = (kind == KeyKind::Char).then(|| "a".to_owned());
    KeyEvent {
        kind,
        code: "KeyA".into(),
        key: "a".into(),
        text,
        modifiers: 0,
        repeat: false,
    }
}

fn mobile_request() -> ViewportRequest {
    ViewportRequest {
        viewport: Viewport {
            w: 390,
            h: 664,
            dpr: 3.0,
        },
        mobile: MobileEmulation::Layout,
    }
}

#[test]
fn handshake_hello_features_tab_updates_visibility_and_stills() {
    let mut h = Harness::new(options(AttachMode::Control, Some("host_1")));
    assert_eq!(h.run(AttachInput::SetVisible { visible: false }), []);
    let started = h.run(AttachInput::Start);
    assert_eq!(state(&started), Some(&ConnectionState::Connecting));
    assert!(
        matches!(&started[1], AttachOutput::Connect { options, .. } if options.slice_key.as_deref() == Some("host_1"))
    );

    let opened = h.open();
    let [ClientMessage::Hello(hello)] = &sent(&opened)[..] else {
        panic!()
    };
    assert_eq!(
        (hello.protocol, &hello.mode, hello.visible),
        (1, &AttachMode::Control, false)
    );
    assert_eq!(hello.features, ["selection", "scroll_metrics"]);
    assert!(
        timer(&opened, TimerKind::Watchdog).is_some() && timer(&opened, TimerKind::Ping).is_some()
    );

    let welcomed = h.host("hello");
    assert_eq!(
        state(&welcomed),
        Some(&ConnectionState::Attached {
            mode: AttachMode::Control
        })
    );
    for name in ["control_handoff", "viewport", "nav", "cursor", "text_input"] {
        assert!(h.host(name).contains(&AttachOutput::TabChanged), "{name}");
    }
    assert_eq!(
        h.machine.tab().nav.as_ref().unwrap().url,
        "https://github.com/login"
    );
    assert!(matches!(
        notices(&h.host("unknown_type"))[..],
        [Notice::UnknownMessage { .. }]
    ));
    assert!(matches!(
        notices(&h.host("error"))[..],
        [Notice::HostError(_)]
    ));

    assert_eq!(
        sent(&h.run(AttachInput::SetVisible { visible: true })),
        [ClientMessage::Visibility { visible: true }]
    );
    assert_eq!(
        sent(&h.run(AttachInput::RequestKeyframe {
            reason: KeyframeReason::Flush
        })),
        [ClientMessage::KeyframeRequest {
            reason: KeyframeReason::Flush
        }]
    );
    assert!(matches!(
        notices(&h.run(AttachInput::Resize(Viewport {
            w: 10,
            h: 10,
            dpr: 1.0
        })))[..],
        [Notice::InvalidInput(InputError::BadViewport { .. })]
    ));
}

#[test]
fn binary_video_still_and_malformed_frame_recovery() {
    let mut h = Harness::attached();
    let idr = h.frame("h264_idr");
    assert_eq!(sent(&idr), [ClientMessage::Ack { seq: 1 }]);
    assert!(
        matches!(&idr[1], AttachOutput::Video(f) if f.keyframe && f.format_changed && f.stream_id == 7)
    );

    assert!(matches!(&h.frame("h264_delta")[1], AttachOutput::Video(f) if !f.keyframe));
    assert!(
        matches!(&h.frame("h264_format_change_idr")[1], AttachOutput::Video(f) if f.format_changed && f.stream_id == 8)
    );
    assert!(matches!(&h.frame("extended_header")[1], AttachOutput::Video(f) if f.stream_id == 8));
    assert!(
        matches!(&h.frame("jpeg_still")[1], AttachOutput::Still { kind: StillKind::Still, jpeg, .. } if jpeg.starts_with(&[0xFF, 0xD8]))
    );
    assert!(matches!(
        &h.frame("jpeg_thumbnail")[1],
        AttachOutput::Still {
            kind: StillKind::Thumbnail,
            ..
        }
    ));
    assert!(matches!(
        notices(&h.frame("unknown_kind"))[..],
        [Notice::UnknownMediaKind { kind: 200 }]
    ));

    let bad_len = h.frame("invalid_header_len");
    assert_eq!(
        sent(&bad_len),
        [
            ClientMessage::Ack { seq: 9 },
            ClientMessage::KeyframeRequest {
                reason: KeyframeReason::Gap
            }
        ]
    );
    let magic = h.frame("invalid_bad_magic");
    assert_eq!(sent(&magic), []);
    assert!(matches!(
        notices(&magic)[..],
        [Notice::MalformedFrame(HeaderError::BadMagic { .. })]
    ));
    assert!(matches!(
        notices(&h.frame("h264_delta"))[..],
        [Notice::VideoDropped(VideoDrop::AwaitingKeyframe {
            stream_id: 7
        })]
    ));
    assert!(
        matches!(&h.frame("h264_idr")[1], AttachOutput::Video(f) if f.keyframe && !f.format_changed)
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn control_handoff_input_coalescing_dialog_and_view_mode_gating() {
    let mut h = Harness::control();
    h.run(AttachInput::Start);
    h.open();
    h.run(AttachInput::TakeControl);
    assert!(sent(&h.host("hello")).contains(&ClientMessage::Control {
        op: ControlOp::Take
    }));
    h.host("control_user_this");
    assert!(h.machine.tab().holds_control());

    assert_eq!(
        sent(&h.run(AttachInput::Mouse(mouse(MouseKind::Move, 1.0)))).len(),
        1
    );
    h.now += 4;
    let queued = h.run(AttachInput::Mouse(mouse(MouseKind::Move, 2.0)));
    assert_eq!(sent(&queued), []);
    h.now += 2;
    h.run(AttachInput::Mouse(mouse(MouseKind::Move, 3.0)));
    let typed = h.run(AttachInput::Key(key(KeyKind::RawKeyDown)));
    let msgs = sent(&typed);
    assert!(matches!(&msgs[0], ClientMessage::Mouse(e) if (e.x - 3.0).abs() < f64::EPSILON));
    assert!(matches!(&msgs[1], ClientMessage::Key(_)));
    assert_eq!(sent(&h.fire(&queued, TimerKind::InputFlush)), []);

    let reply = DialogReply {
        id: "d1".into(),
        accept: true,
        text: Some("ok".into()),
    };
    assert_eq!(
        sent(&h.run(AttachInput::DialogReply(reply.clone()))),
        [ClientMessage::DialogReply(reply)]
    );
    assert_eq!(
        sent(&h.run(AttachInput::Ime(ImeEvent {
            op: ImeOp::Commit,
            text: Some("日本".into()),
            selection: None,
            replacement: Some(TextRange { start: 0, end: 3 }),
        })))
        .len(),
        1
    );
    assert_eq!(
        sent(&h.run(AttachInput::Nav(NavCommand {
            op: NavOp::Navigate,
            url: Some("https://example.com/".into())
        })))
        .len(),
        1
    );
    assert!(matches!(
        notices(&h.run(AttachInput::Mouse(mouse(MouseKind::Move, f64::NAN))))[..],
        [Notice::InvalidInput(_)]
    ));

    h.run(AttachInput::ReleaseControl);
    h.host("control_agent");
    assert!(matches!(
        notices(&h.run(AttachInput::Key(key(KeyKind::RawKeyDown))))[..],
        [Notice::InputDropped {
            reason: DropReason::NotInControl,
            ..
        }]
    ));

    // View mode never sends control or input, but allows stills and stats.
    let mut view = Harness::new(options(AttachMode::View, None));
    view.run(AttachInput::Start);
    view.open();
    view.host("hello_view_handoff");
    assert!(matches!(
        notices(&view.run(AttachInput::TakeControl))[..],
        [Notice::InputDropped {
            reason: DropReason::ReadOnly,
            ..
        }]
    ));
    assert_eq!(
        sent(&view.run(AttachInput::UpdateSettings(SettingsUpdate {
            quality: Some(Quality::High),
            stats: Some(true),
            ..SettingsUpdate::default()
        }))),
        [ClientMessage::Settings(SettingsUpdate {
            stats: Some(true),
            ..SettingsUpdate::default()
        })]
    );
    assert_eq!(
        sent(&view.run(AttachInput::RequestStill {
            kind: StillKind::Thumbnail
        }))
        .len(),
        1
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn viewport_scoping_edit_and_touch_across_v1_and_v1_1_hosts() {
    let mut h = Harness::control();
    h.run(AttachInput::Start);
    h.open();
    h.host("hello_v1_1");
    assert_eq!(
        resizes(&h.run(AttachInput::SetViewport(Some(mobile_request())))),
        []
    );
    h.run(AttachInput::TakeControl);
    let gained = h.host("control_user_this");
    assert_eq!(
        resizes(&gained),
        [ResizeRequest {
            viewport: mobile_request().viewport,
            scope: Some(ViewportScope::Control),
            mobile: Some(MobileEmulation::Layout),
        }]
    );
    assert_eq!(resizes(&h.host("viewport_control_v1_1")), []);
    assert_eq!(
        resizes(&h.run(AttachInput::SetViewport(None))),
        [ResizeRequest {
            viewport: Viewport {
                w: 1280,
                h: 800,
                dpr: 1.0
            },
            scope: Some(ViewportScope::Control),
            mobile: Some(MobileEmulation::Off),
        }]
    );

    let copy = EditCommand {
        op: EditOp::Copy,
        text: None,
    };
    let touch = TouchEvent {
        kind: TouchKind::Start,
        id: 1,
        x: 10.0,
        y: 20.0,
        radius: None,
        pressure: None,
        modifiers: 0,
    };
    assert_eq!(
        sent(&h.run(AttachInput::Edit(copy.clone()))),
        [ClientMessage::Edit(copy.clone())]
    );
    assert_eq!(
        sent(&h.run(AttachInput::Touch(touch.clone()))),
        [ClientMessage::Touch(touch.clone())]
    );
    assert!(matches!(
        notices(&h.run(AttachInput::Edit(EditCommand {
            op: EditOp::Paste,
            text: None
        })))[..],
        [Notice::InvalidInput(InputError::BadPaste { bytes: 0 })]
    ));
    assert!(h.host("clipboard_v1_1").iter().any(|o| matches!(
        o,
        AttachOutput::Clipboard {
            op: EditOp::Copy,
            ..
        }
    )));
    assert!(
        h.host("selection_v1_1").contains(&AttachOutput::TabChanged)
            && h.host("scroll_v1_1").contains(&AttachOutput::TabChanged)
    );

    // v1 host gets plain resizes, restores viewport on release, and drops unsupported edit/touch.
    let mut v1 = Harness::holding_control();
    assert_eq!(
        resizes(&v1.run(AttachInput::SetViewport(Some(mobile_request())))),
        [plain_resize(mobile_request().viewport)]
    );
    v1.recv(SocketMessage::Text(
        r#"{"type":"viewport","w":390,"h":664,"dpr":3}"#.into(),
    ));
    assert_eq!(
        sent(&v1.run(AttachInput::ReleaseControl)),
        [
            ClientMessage::Resize(plain_resize(Viewport {
                w: 1280,
                h: 800,
                dpr: 1.0
            })),
            ClientMessage::Control {
                op: ControlOp::Release
            },
        ]
    );
    assert!(matches!(
        notices(&v1.run(AttachInput::Edit(copy)))[..],
        [Notice::InputDropped {
            reason: DropReason::Unsupported,
            ..
        }]
    ));
    assert!(matches!(
        notices(&v1.run(AttachInput::Touch(touch)))[..],
        [Notice::InputDropped {
            reason: DropReason::Unsupported,
            ..
        }]
    ));

    // Scoped host without mobile emulation reports unsupported once.
    let mut hello = fixture_json("messages/host_to_client/hello_v1_1.json");
    hello["features"] = serde_json::json!(["viewport_scope"]);
    let mut scoped = Harness::control();
    scoped.run(AttachInput::Start);
    scoped.open();
    scoped.recv(SocketMessage::Text(hello.to_string()));
    scoped.run(AttachInput::TakeControl);
    scoped.host("control_user_this");
    assert_eq!(
        notices(&scoped.run(AttachInput::SetViewport(Some(mobile_request())))).len(),
        1
    );
    assert_eq!(
        notices(&scoped.run(AttachInput::SetViewport(Some(mobile_request())))).len(),
        0
    );
}

#[test]
fn reconnect_grace_period_budget_foreground_and_wrong_replica() {
    let mut h = Harness::holding_control();
    h.run(AttachInput::UpdateSettings(SettingsUpdate {
        stats: Some(true),
        ..SettingsUpdate::default()
    }));
    let lost = h.close(1006, "");
    assert!(matches!(
        state(&lost),
        Some(ConnectionState::Reconnecting { failures: 1, .. })
    ));
    h.fire(&lost, TimerKind::Reconnect);
    h.open();
    let grace = message_text("host_to_client/hello").replace(
        r#""control":{"holder":null,"owner":"agent"}"#,
        r#""control":{"holder":null,"owner":"user","user_id":"user_1"}"#,
    );
    assert_eq!(
        sent(&h.recv(SocketMessage::Text(grace))),
        [
            ClientMessage::Control {
                op: ControlOp::Take
            },
            ClientMessage::Settings(SettingsUpdate {
                stats: Some(true),
                ..SettingsUpdate::default()
            }),
        ]
    );

    // After grace period or another device taking control, wish is cleared.
    let mut post_grace = Harness::holding_control();
    let lost = post_grace.close(1012, "restart");
    post_grace.fire(&lost, TimerKind::Reconnect);
    post_grace.open();
    assert_eq!(sent(&post_grace.host("hello")), []);
    let mut other_dev = Harness::holding_control();
    other_dev.host("control_user_other");
    assert!(!other_dev.machine.wants_control());

    // Budget exhaustion and foreground reset + skip backoff.
    let mut bud = Harness::budgeted(1);
    let a1 = bud.attempt();
    let r1 = bud.run(AttachInput::ConnectFailed {
        attempt: a1,
        error: TransportError::Timeout {
            message: "slow".into(),
        },
    });
    bud.fire(&r1, TimerKind::Reconnect);
    let a2 = bud.attempt();
    let ex = bud.run(AttachInput::Ended {
        attempt: a2,
        end: SocketEnd::HandshakeRejected { status: 503 },
    });
    assert!(matches!(
        state(&ex),
        Some(ConnectionState::Failed {
            error: AttachFailure::ReconnectBudgetExhausted { attempts: 1, .. }
        })
    ));
    assert_eq!(
        state(&bud.run(AttachInput::Foreground)),
        Some(&ConnectionState::Connecting)
    );

    // Wrong replica redials once without slice_key, then fails.
    let mut rep = Harness::new(options(AttachMode::View, Some("host_1")));
    rep.run(AttachInput::Start);
    rep.open();
    let redial = rep.close(4400, "wrong replica");
    assert!(redial.iter().any(
        |o| matches!(o, AttachOutput::Connect { options, .. } if options.slice_key.is_none())
    ));
    rep.open();
    assert_eq!(
        state(&rep.close(4400, "wrong replica")),
        Some(&ConnectionState::Failed {
            error: AttachFailure::WrongReplica
        })
    );
}

#[test]
fn ping_watchdog_clock_jump_stop_and_stale_attempt_guards() {
    let mut h = Harness::control();
    h.run(AttachInput::Start);
    let opened = h.open();
    h.host("hello");
    assert_eq!(
        sent(&h.fire(&opened, TimerKind::Ping)),
        [ClientMessage::Ping { nonce: "p1".into() }]
    );

    let (wd, delay) = timer(&opened, TimerKind::Watchdog).unwrap();
    h.now = 1_000 + delay - 5_000;
    h.host("pong");
    h.now = 1_000 + delay;
    let rearmed = h.run(AttachInput::TimerFired { token: wd });
    let (wd2, rem) = timer(&rearmed, TimerKind::Watchdog).unwrap();
    assert_eq!(rem, 25_000);
    h.now += rem;
    let stalled = h.run(AttachInput::TimerFired { token: wd2 });
    assert!(matches!(
        state(&stalled),
        Some(ConnectionState::Reconnecting {
            reason: LinkError::Stalled { .. },
            ..
        })
    ));

    // Backward clock jump re-arms instead of stalling.
    let mut jump = Harness::control();
    jump.run(AttachInput::Start);
    jump.now = 1_000_000;
    let (wd, _) = timer(&jump.open(), TimerKind::Watchdog).unwrap();
    jump.now = 5;
    let fired = jump.run(AttachInput::TimerFired { token: wd });
    assert!(state(&fired).is_none() && timer(&fired, TimerKind::Watchdog).is_some());

    // Stop cancels reconnect timer and ignores stale attempt traffic.
    let mut stop = Harness::attached();
    let old = stop.attempt();
    let lost = stop.close(1006, "");
    let (tok, _) = timer(&lost, TimerKind::Reconnect).unwrap();
    assert_eq!(
        stop.run(AttachInput::Message {
            attempt: old,
            message: SocketMessage::Text(message_text("host_to_client/nav"))
        }),
        []
    );
    let stopped = stop.run(AttachInput::Stop);
    assert!(
        stopped.contains(&AttachOutput::CancelTimer { token: tok })
            && state(&stopped) == Some(&ConnectionState::Stopped)
    );
    assert_eq!(stop.run(AttachInput::TimerFired { token: tok }), []);
}

#[test]
fn close_codes_handshake_errors_tab_closed_and_contract_violations() {
    let mut ended = Harness::attached();
    ended.host("tab_closed");
    let closed = ended.close(4404, "tab closed");
    assert_eq!(
        closed.last(),
        Some(&AttachOutput::TabEnded {
            reason: Some(TabClosedReason::Crashed)
        })
    );

    for (code, reason, prefix) in [
        (1000, "", "Closed { reason: ServerClosed { code: 1000"),
        (
            1008,
            "authentication required",
            "Failed { error: AuthenticationRequired",
        ),
        (1008, "not authorized", "Failed { error: AccessDenied"),
        (4403, "", "Failed { error: AccessDenied"),
        (4426, "", "Failed { error: ProtocolUnsupported"),
        (1002, "", "Failed { error: ProtocolViolation"),
        (4500, "", "Failed { error: ServerError"),
        (1013, "", "Reconnecting { reason: SocketClosed { code: 1013"),
        (1006, "", "Reconnecting { reason: SocketClosed { code: 1006"),
    ] {
        let mut h = Harness::attached();
        let reached = format!("{:?}", state(&h.close(code, reason)).unwrap());
        assert!(reached.starts_with(prefix), "{code}: {reached}");
    }

    let mut auth = Harness::control();
    auth.run(AttachInput::Start);
    let a = auth.attempt();
    assert!(
        matches!(state(&auth.run(AttachInput::Ended { attempt: a, end: SocketEnd::HandshakeRejected { status: 401 } })), Some(ConnectionState::Failed { error }) if error.requires_sign_in())
    );

    let mut mismatch = Harness::control();
    mismatch.run(AttachInput::Start);
    mismatch.open();
    let future = message_text("host_to_client/hello").replace(r#""protocol":1"#, r#""protocol":2"#);
    assert!(matches!(
        state(&mismatch.recv(SocketMessage::Text(future))),
        Some(ConnectionState::Failed {
            error: AttachFailure::ProtocolUnsupported { .. }
        })
    ));

    let mut early = Harness::control();
    early.run(AttachInput::Start);
    assert!(matches!(
        state(&early.recv(SocketMessage::Text(message_text("host_to_client/hello")))),
        Some(ConnectionState::Failed {
            error: AttachFailure::Unrecoverable(LinkError::HostContract { .. })
        })
    ));

    let mut mal = Harness::attached();
    assert!(matches!(
        notices(&mal.recv(SocketMessage::Text("{".into())))[..],
        [Notice::MalformedMessage(_)]
    ));
}

fn chrome_viewer(mode: AttachMode, read_only: bool) -> Harness {
    let mut v = Harness {
        machine: RemoteBrowserAttach::new_chrome(
            AttachConfig::default(),
            options(mode, Some("host_a")),
            FixedJitter(0),
        ),
        now: 1_000,
    };
    v.run(AttachInput::Start);
    assert_eq!(sent(&v.open()), []);
    let ready = v.recv(SocketMessage::Text(
        serde_json::json!({"type":"ready","read_only":read_only}).to_string(),
    ));
    assert!(matches!(
        state(&ready),
        Some(ConnectionState::Attached { .. })
    ));
    v
}

fn chrome_sent(outputs: &[AttachOutput]) -> Vec<serde_json::Value> {
    outputs
        .iter()
        .filter_map(|o| match o {
            AttachOutput::Send {
                message: SocketMessage::Text(t),
                ..
            } => Some(serde_json::from_str(t).unwrap()),
            _ => None,
        })
        .collect()
}

#[test]
fn chrome_viewer_framing_input_read_only_resize_and_failure_codes() {
    let mut v = chrome_viewer(AttachMode::Control, false);
    let wd = v.machine.watchdog_timer.unwrap();
    let frame = |seq: u64| {
        let header = serde_json::json!({"seq":seq,"width":480,"height":360}).to_string();
        let mut bytes = u32::try_from(header.len()).unwrap().to_be_bytes().to_vec();
        bytes.extend_from_slice(header.as_bytes());
        bytes.extend_from_slice(&[0xff, 0xd8, 0xff, 0xd9]);
        SocketMessage::Binary(bytes)
    };
    assert!(
        v.recv(frame(3))
            .iter()
            .any(|o| matches!(o, AttachOutput::ChromeFrame { .. }))
    );
    assert_eq!(
        chrome_sent(&v.recv(frame(2))),
        [serde_json::json!({"type":"frame_ack","seq":2})]
    );
    v.now += v.machine.config.silence_timeout_ms;
    assert_eq!(v.run(AttachInput::TimerFired { token: wd }), []);

    let mut down = mouse(MouseKind::Down, 23.5);
    down.modifiers = modifiers::ALT | modifiers::SHIFT | modifiers::LEFT_BUTTON;
    let press = chrome_sent(&v.run(AttachInput::Mouse(down))).pop().unwrap();
    assert_eq!(
        (&press["x"], &press["buttons"], &press["modifiers"]),
        (
            &serde_json::json!(23.5),
            &serde_json::json!(1),
            &serde_json::json!(9)
        )
    );
    assert_eq!(
        chrome_sent(&v.run(AttachInput::Key(key(KeyKind::Char))))[0],
        serde_json::json!({"type":"text","text":"a"})
    );

    // Read-only Chrome blocks control input but allows frame resize.
    let mut ro = chrome_viewer(AttachMode::Control, true);
    assert_eq!(
        chrome_sent(&ro.run(AttachInput::Key(key(KeyKind::RawKeyDown)))),
        Vec::<serde_json::Value>::new()
    );
    assert_eq!(
        chrome_sent(&ro.run(AttachInput::SetViewport(Some(mobile_request())))),
        [serde_json::json!({"type":"resize","width":390,"height":664,"device_scale_factor":2.0})]
    );

    // Truncated frames produce notice; visibility reconnect re-sends size; 44xx codes fail without TabEnded.
    assert!(matches!(
        v.recv(SocketMessage::Binary(vec![0, 0, 0, 5, 1]))
            .as_slice(),
        [AttachOutput::Notice(Notice::MalformedMessage(_))]
    ));
    v.run(AttachInput::SetViewport(Some(mobile_request())));
    v.run(AttachInput::SetVisible { visible: false });
    v.run(AttachInput::SetVisible { visible: true });
    v.open();
    assert_eq!(
        chrome_sent(&v.recv(SocketMessage::Text(
            r#"{"type":"ready","read_only":false}"#.into()
        )))[0]["type"],
        "resize"
    );
    for code in [4403, 4404, 4460] {
        let mut c = chrome_viewer(AttachMode::Control, false);
        let res = c.close(code, "");
        assert!(matches!(state(&res), Some(ConnectionState::Failed { .. })));
        assert!(
            !res.iter()
                .any(|o| matches!(o, AttachOutput::TabEnded { .. }))
        );
    }
}
