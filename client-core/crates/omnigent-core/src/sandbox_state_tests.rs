//! Tests of `crate::sandbox_state`: launch phases, liveness transitions, and operation rules.

use omnigent_protocol::sessions::{SandboxStage, SandboxStatus};
use serde_json::json;

use super::*;

fn status(stage: &str) -> SandboxStatus {
    SandboxStatus {
        stage: SandboxStage::parse(stage),
        error: (stage == "failed").then(|| "No capacity".to_owned()),
        provider: Some("example".to_owned()),
        details: (stage == "action_required").then(|| "Sign in on your laptop.".to_owned()),
    }
}

fn launch(stage: &str) -> SandboxLaunch {
    SandboxLaunch::of(&status(stage)).unwrap_or_else(|| panic!("{stage} is a launch"))
}

fn owned() -> SandboxSignals {
    SandboxSignals {
        host_sandbox: Some("Modal Sandbox".to_owned()),
        host_id: Some("host-1".to_owned()),
        can_edit: true,
        is_owner: true,
        ..SandboxSignals::default()
    }
}

fn state(signals: &SandboxSignals) -> SandboxState {
    sandbox_state(signals).expect("a sandbox session")
}

fn launched(host: Option<bool>, runner: Option<bool>, resumable: bool, turn: bool) -> SandboxState {
    state(&SandboxSignals {
        host_online: host,
        runner_online: runner,
        host_resumable: Some(resumable),
        turn_active: turn,
        ..owned()
    })
}

fn op(state: &SandboxState, operation: SandboxOperation) -> (&str, Option<&str>) {
    let found = state
        .operations
        .iter()
        .find(|c| c.operation == operation)
        .expect("listed");
    (&found.title, found.unavailable_reason.as_deref())
}

#[test]
fn launch_stages_serialize_and_profiles_validate() {
    for (wire, in_progress) in [
        ("provisioning", true),
        ("action_required", false),
        ("cloning", true),
        ("starting", true),
        ("connecting", true),
        ("ready", false),
        ("failed", false),
    ] {
        let stage = LaunchStage::of(&SandboxStage::parse(wire)).expect(wire);
        assert_eq!(stage.wire(), wire);
        assert_eq!(stage.is_in_progress(), in_progress, "{wire}");
    }
    assert_eq!(SandboxLaunch::of(&status("brand_new")), None);
    assert_eq!(launch("ready").unfinished(), None);
    assert_eq!(launch("cloning").unfinished(), Some(launch("cloning")));

    for saved in [launch("action_required"), launch("failed"), launch("ready")] {
        assert_eq!(
            SandboxLaunch::from_value(&saved.to_value()),
            Ok(Some(saved))
        );
    }
    assert_eq!(
        SandboxLaunch::from_value(&json!({"stage": "brand_new"})),
        Ok(None)
    );
    assert!(SandboxLaunch::from_value(&json!({"stage": "failed", "error": 1})).is_err());

    assert_eq!(
        SandboxProfileName::of(&json!({"id": "gpu", "name": "GPU box", "provider": "modal"})),
        Some(SandboxProfileName {
            provider: "modal".into(),
            name: "GPU box".into()
        })
    );
    assert_eq!(
        SandboxProfileName::of(&json!({"provider": "modal", "name": ""})),
        None
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn detects_sandbox_resolves_titles_and_tracks_phases() {
    assert_eq!(
        sandbox_state(&SandboxSignals {
            host_id: Some("mac".into()),
            ..SandboxSignals::default()
        }),
        None
    );
    assert_eq!(
        sandbox_state(&SandboxSignals {
            host_resumable: Some(true),
            ..SandboxSignals::default()
        }),
        None
    );

    let profile = SandboxProfileName {
        provider: "daytona".into(),
        name: "GPU box".into(),
    };
    assert_eq!(state(&owned()).title, "Modal Sandbox");
    assert_eq!(
        state(&SandboxSignals {
            profile: Some(profile.clone()),
            ..SandboxSignals::default()
        })
        .title,
        "Daytona Sandbox"
    );
    assert_eq!(
        state(&SandboxSignals {
            launch: Some(launch("cloning")),
            profile: Some(profile),
            ..owned()
        })
        .title,
        "Example Sandbox"
    );
    assert_eq!(
        state(&SandboxSignals {
            launch: Some(SandboxLaunch {
                provider: Some(String::new()),
                ..launch("cloning")
            }),
            ..owned()
        })
        .title,
        "Modal Sandbox"
    );
    assert_eq!(
        state(&SandboxSignals {
            host_sandbox: None,
            host_resumable: Some(true),
            ..owned()
        })
        .title,
        "Sandbox"
    );

    let mut signals = SandboxSignals {
        can_edit: true,
        is_owner: true,
        ..SandboxSignals::default()
    };
    for (wire, stage) in [
        ("provisioning", LaunchStage::Provisioning),
        ("cloning", LaunchStage::Cloning),
        ("starting", LaunchStage::Starting),
        ("connecting", LaunchStage::Connecting),
    ] {
        signals.launch = Some(launch(wire));
        let shown = state(&signals);
        assert_eq!(
            (shown.phase, shown.stage),
            (SandboxPhase::Launching, Some(stage))
        );
    }
    signals.launch = Some(launch("ready"));
    signals.host_id = Some("host-1".into());
    signals.host_online = Some(true);
    signals.runner_online = Some(true);
    let ready = state(&signals);
    assert_eq!((ready.phase, ready.stage), (SandboxPhase::Running, None));

    let waiting = state(&SandboxSignals {
        launch: Some(launch("action_required")),
        ..owned()
    });
    assert_eq!(
        (waiting.phase, waiting.details.as_deref()),
        (
            SandboxPhase::ActionRequired,
            Some("Sign in on your laptop.")
        )
    );
    let failed = state(&SandboxSignals {
        launch: Some(launch("failed")),
        ..owned()
    });
    assert_eq!(
        (failed.phase, failed.error.as_deref()),
        (SandboxPhase::Failed, Some("No capacity"))
    );

    assert_eq!(
        launched(None, Some(true), false, false).phase,
        SandboxPhase::Running
    );
    assert_eq!(
        launched(Some(true), Some(false), false, false).phase,
        SandboxPhase::AgentAsleep
    );
    assert_eq!(
        launched(Some(false), Some(false), true, false).phase,
        SandboxPhase::Asleep
    );
    assert_eq!(
        launched(Some(false), Some(false), false, false).phase,
        SandboxPhase::Offline
    );
    assert_eq!(
        launched(Some(false), Some(false), true, true).phase,
        SandboxPhase::Waking
    );
    assert_eq!(
        launched(None, None, true, false).phase,
        SandboxPhase::Unknown
    );
    assert_eq!(
        state(&SandboxSignals {
            host_id: None,
            ..owned()
        })
        .phase,
        SandboxPhase::Offline
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn wake_and_stop_operations_enforce_phase_binding_and_permissions() {
    let (wake, stop) = (SandboxOperation::Wake, SandboxOperation::Stop);
    assert_eq!(
        op(&launched(Some(false), Some(false), true, false), wake),
        ("Wake", None)
    );
    assert_eq!(
        op(&launched(Some(true), Some(false), false, false), wake),
        ("Start Agent", None)
    );
    assert_eq!(
        op(&launched(Some(false), Some(false), false, false), wake),
        ("Launch Again", None)
    );
    let failed = state(&SandboxSignals {
        launch: Some(launch("failed")),
        host_online: Some(false),
        ..owned()
    });
    assert_eq!(op(&failed, wake), ("Retry Launch", None));
    assert!(!failed.operations[0].is_destructive);

    for (signals, expected) in [
        (
            SandboxSignals {
                launch: Some(launch("failed")),
                host_id: Some(String::new()),
                ..owned()
            },
            "no sandbox to start",
        ),
        (
            SandboxSignals {
                launch: Some(launch("cloning")),
                ..owned()
            },
            "already launching",
        ),
        (
            SandboxSignals {
                host_online: Some(false),
                turn_active: true,
                ..owned()
            },
            "already waking",
        ),
        (
            SandboxSignals {
                runner_online: Some(true),
                ..owned()
            },
            "already running",
        ),
        (owned(), "not reported"),
        (
            SandboxSignals {
                host_online: Some(false),
                can_edit: false,
                ..owned()
            },
            VIEW_ONLY_REASON,
        ),
    ] {
        assert!(op(&state(&signals), wake).1.unwrap().contains(expected));
    }

    let running = launched(Some(true), Some(true), false, false);
    assert_eq!(op(&running, stop), ("Stop Agent", None));
    assert!(running.operations[1].is_destructive);
    for (signals, expected) in [
        (
            SandboxSignals {
                runner_online: Some(true),
                is_owner: false,
                ..owned()
            },
            OWNER_ONLY_REASON,
        ),
        (
            SandboxSignals {
                launch: Some(launch("starting")),
                ..owned()
            },
            "has not started",
        ),
        (
            SandboxSignals {
                host_online: Some(true),
                turn_active: true,
                ..owned()
            },
            "has not started",
        ),
        (
            SandboxSignals {
                host_online: Some(false),
                host_resumable: Some(true),
                ..owned()
            },
            "not running",
        ),
        (
            SandboxSignals {
                launch: Some(launch("failed")),
                ..owned()
            },
            "not running",
        ),
    ] {
        assert!(op(&state(&signals), stop).1.unwrap().contains(expected));
    }
}
