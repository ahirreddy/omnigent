//! Tests of `crate::sandbox_state`: launch phases, liveness transitions, and operation rules.

use omnigent_protocol::sessions::{SandboxStage, SandboxStatus};
use serde_json::json;

use super::*;

fn launch(stage: &str) -> SandboxLaunch {
    let st = SandboxStatus {
        stage: SandboxStage::parse(stage),
        error: (stage == "failed").then(|| "No capacity".into()),
        provider: Some("example".into()),
        details: (stage == "action_required").then(|| "Sign in on your laptop.".into()),
    };
    SandboxLaunch::of(&st).unwrap_or_else(|| panic!("{stage}"))
}

fn sig(spec: &str) -> SandboxSignals {
    let mut s = SandboxSignals {
        host_sandbox: Some("Modal Sandbox".into()),
        host_id: Some("host-1".into()),
        can_edit: true,
        is_owner: true,
        ..SandboxSignals::default()
    };
    for part in spec.split(';').filter(|p| !p.is_empty()) {
        match part {
            "h=1" => s.host_online = Some(true),
            "h=0" => s.host_online = Some(false),
            "r=1" => s.runner_online = Some(true),
            "r=0" => s.runner_online = Some(false),
            "res" => s.host_resumable = Some(true),
            "turn" => s.turn_active = true,
            "view" => s.can_edit = false,
            "!own" => s.is_owner = false,
            "no_id" => s.host_id = None,
            "empty_id" => s.host_id = Some(String::new()),
            "no_sbx" => s.host_sandbox = None,
            "prof" => {
                s.profile = Some(SandboxProfileName {
                    provider: "daytona".into(),
                    name: "GPU box".into(),
                });
            }
            "empty_prov" => {
                s.launch = Some(SandboxLaunch {
                    provider: Some(String::new()),
                    ..launch("cloning")
                });
            }
            stage => s.launch = Some(launch(stage)),
        }
    }
    s
}

fn state(spec: &str) -> SandboxState {
    sandbox_state(&sig(spec)).expect(spec)
}

fn op(spec: &str, which: SandboxOperation) -> (String, Option<String>, bool) {
    let st = state(spec);
    let f = st.operations.iter().find(|c| c.operation == which).unwrap();
    (
        f.title.clone(),
        f.unavailable_reason.clone(),
        f.is_destructive,
    )
}

#[test]
fn launch_stages_serialize_and_profiles_validate() {
    for (wire, prog) in [
        ("provisioning", true),
        ("action_required", false),
        ("cloning", true),
        ("starting", true),
        ("connecting", true),
        ("ready", false),
        ("failed", false),
    ] {
        let s = LaunchStage::of(&SandboxStage::parse(wire)).expect(wire);
        assert_eq!((s.wire(), s.is_in_progress()), (wire, prog));
    }
    let bad = SandboxStatus {
        stage: SandboxStage::parse("brand_new"),
        error: None,
        provider: None,
        details: None,
    };
    assert_eq!(SandboxLaunch::of(&bad), None);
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
    let p = SandboxProfileName::of(&json!({"id": "gpu", "name": "GPU box", "provider": "modal"}));
    assert_eq!(
        p,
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
fn detects_sandbox_titles_and_phases() {
    let mut non = SandboxSignals {
        host_id: Some("mac".into()),
        ..SandboxSignals::default()
    };
    assert_eq!(sandbox_state(&non), None);
    non.host_id = None;
    non.host_resumable = Some(true);
    assert_eq!(sandbox_state(&non), None);

    for (spec, title) in [
        ("", "Modal Sandbox"),
        ("no_sbx;prof", "Daytona Sandbox"),
        ("cloning;prof", "Example Sandbox"),
        ("empty_prov", "Modal Sandbox"),
        ("no_sbx;res", "Sandbox"),
    ] {
        assert_eq!(state(spec).title, title, "{spec}");
    }
    for (wire, stage) in [
        ("provisioning", LaunchStage::Provisioning),
        ("cloning", LaunchStage::Cloning),
        ("starting", LaunchStage::Starting),
        ("connecting", LaunchStage::Connecting),
    ] {
        let st = state(wire);
        assert_eq!((st.phase, st.stage), (SandboxPhase::Launching, Some(stage)));
    }
    let (w, f) = (state("action_required"), state("failed"));
    assert_eq!(
        (w.phase, w.details.as_deref()),
        (
            SandboxPhase::ActionRequired,
            Some("Sign in on your laptop.")
        )
    );
    assert_eq!(
        (f.phase, f.error.as_deref()),
        (SandboxPhase::Failed, Some("No capacity"))
    );

    for (spec, phase) in [
        ("r=1", SandboxPhase::Running),
        ("ready;h=1;r=1", SandboxPhase::Running),
        ("h=1;r=0", SandboxPhase::AgentAsleep),
        ("h=0;r=0;res", SandboxPhase::Asleep),
        ("h=0;r=0", SandboxPhase::Offline),
        ("h=0;r=0;res;turn", SandboxPhase::Waking),
        ("res", SandboxPhase::Unknown),
        ("no_id", SandboxPhase::Offline),
    ] {
        assert_eq!(state(spec).phase, phase, "{spec}");
    }
}

#[test]
fn wake_and_stop_operations_enforce_rules() {
    let (w, s) = (SandboxOperation::Wake, SandboxOperation::Stop);
    for (which, spec, title, dest) in [
        (w, "h=0;r=0;res", "Wake", false),
        (w, "h=1;r=0", "Start Agent", false),
        (w, "h=0;r=0", "Launch Again", false),
        (w, "failed;h=0", "Retry Launch", false),
        (s, "h=1;r=1", "Stop Agent", true),
    ] {
        let (t, reason, d) = op(spec, which);
        assert_eq!((t.as_str(), reason, d), (title, None, dest), "{spec}");
    }
    for (which, spec, want) in [
        (w, "failed;empty_id", "no sandbox to start"),
        (w, "cloning", "already launching"),
        (w, "h=0;turn", "already waking"),
        (w, "r=1", "already running"),
        (w, "", "not reported"),
        (w, "h=0;view", VIEW_ONLY_REASON),
        (s, "r=1;!own", OWNER_ONLY_REASON),
        (s, "starting", "has not started"),
        (s, "h=1;turn", "has not started"),
        (s, "h=0;res", "not running"),
        (s, "failed", "not running"),
    ] {
        let reason = op(spec, which).1.unwrap();
        assert!(reason.contains(want), "{spec}: {reason}");
    }
}
