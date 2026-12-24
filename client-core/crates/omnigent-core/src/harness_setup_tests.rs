// Tests for the harness setup checklist (mirrors web lib/harnessSetup.test.ts).
use serde_json::json;

use super::*;

fn codex() -> HarnessDefinition {
    HarnessDefinition::from_value(&json!({
        "id": "codex-native",
        "label": "Codex",
        "setup_steps": [
            {"kind": "install", "title": "Install Codex", "detail": "We'll install Codex.",
             "action": "install", "command": null, "status_key": "installed"},
            {"kind": "auth", "title": "Sign in", "detail": "Sign in to Codex.",
             "action": "command", "command": "codex login", "status_key": "authed"},
            {"kind": "note", "title": "Optional", "detail": "", "action": "command",
             "command": "omni setup", "status_key": null}
        ]
    }))
    .unwrap()
}

fn host(availability: &Value) -> SetupHost {
    SetupHost::from_value(&json!({
        "host_id": "h1", "name": "Mac", "status": "online",
        "configured_harnesses": {"codex-native": availability}
    }))
    .unwrap()
}

fn enabled() -> SetupFeatures {
    SetupFeatures::from_value(&json!({
        "features": {"harness_install": true},
        "installable_harnesses": ["codex-native"]
    }))
    .unwrap()
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn availability_and_setup_plan_follow_readiness_and_features() {
    for (raw, expected) in [
        (json!(true), HarnessAvailability::Ready),
        (json!(false), HarnessAvailability::NotConfigured),
        (json!("needs-auth"), HarnessAvailability::NeedsAuth),
        (json!("binary-missing"), HarnessAvailability::BinaryMissing),
        (json!("version-too-low"), HarnessAvailability::VersionTooLow),
        (
            json!("weird"),
            HarnessAvailability::Other {
                value: "weird".into(),
            },
        ),
    ] {
        assert_eq!(HarnessAvailability::from_value(&raw), expected, "{raw}");
    }

    let missing = setup_plan(
        Some(&codex()),
        "codex-native",
        Some(&host(&json!("binary-missing"))),
        &enabled(),
    );
    assert_eq!(missing.steps.len(), 2);
    assert_eq!(missing.steps[0].control, SetupStepControl::Install);
    assert_eq!(
        missing.steps[1].control,
        SetupStepControl::Credential { enabled: false }
    );

    let needs_auth = setup_plan(
        Some(&codex()),
        "codex-native",
        Some(&host(&json!("needs-auth"))),
        &enabled(),
    );
    assert_eq!(needs_auth.steps[0].status, SetupStepStatus::Done);
    assert_eq!(
        needs_auth.steps[1].control,
        SetupStepControl::Credential { enabled: true }
    );

    let ready = setup_plan(
        Some(&codex()),
        "codex-native",
        Some(&host(&json!(true))),
        &enabled(),
    );
    assert!(
        ready.all_done
            && ready
                .steps
                .iter()
                .all(|s| s.control == SetupStepControl::None)
    );

    let manual = setup_plan(
        Some(&codex()),
        "codex-native",
        Some(&host(&json!("binary-missing"))),
        &SetupFeatures::default(),
    );
    assert_eq!(
        manual.steps[0].control,
        SetupStepControl::Command {
            command: "omni setup".into()
        }
    );
    assert_eq!(
        manual.steps[1].control,
        SetupStepControl::Command {
            command: "codex login".into()
        }
    );

    let tmux = setup_plan(
        Some(&codex()),
        "codex-native",
        Some(&host(&json!("tmux-unavailable"))),
        &SetupFeatures::default(),
    );
    assert!(!tmux.all_done && tmux.steps.last().unwrap().kind == "tmux");
    assert!(setup_plan(None, "goose-native", None, &enabled()).needs_omni_setup);
    assert_eq!(
        step_status(Some("mystery"), Some(&HarnessAvailability::Ready)),
        SetupStepStatus::Unknown
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn credentials_inventory_host_ordering_and_definitions() {
    let mut offline = host(&json!("binary-missing"));
    offline.status = "offline".into();
    assert!(
        !installable(&enabled(), "codex-native", Some(&offline))
            && !authable(&enabled(), "codex-native", Some(&offline))
    );

    let detected = [
        DetectedCredential {
            family: "anthropic".into(),
            source: "$A".into(),
            env_var: Some("A".into()),
        },
        DetectedCredential {
            family: "openai".into(),
            source: "$O".into(),
            env_var: Some("O".into()),
        },
    ];
    assert_eq!(
        adoptable_credential("codex-native", &detected).map(|f| f.family),
        Some("openai".to_owned())
    );
    assert_eq!(adoptable_credential("claude-native", &detected[1..]), None);

    assert_eq!(
        credential_body(&CredentialInput::Key {
            secret: " sk-1 ".into()
        }),
        Ok(json!({"kind": "key", "secret": "sk-1"}))
    );
    assert!(credential_body(&CredentialInput::Key { secret: " ".into() }).is_err());
    assert!(
        credential_body(&CredentialInput::Gateway {
            base_url: "ftp://x".into(),
            secret: "k".into()
        })
        .is_err()
    );
    assert_eq!(
        credential_body(&CredentialInput::Gateway {
            base_url: "https://openrouter.ai/api/v1".into(),
            secret: "k".into()
        }),
        Ok(json!({"kind": "gateway", "base_url": "https://openrouter.ai/api/v1", "secret": "k"}))
    );

    let rows = inventory(Some(&host(&json!("needs-auth"))));
    let codex_row = rows
        .iter()
        .find(|r| r.harness.harness == "codex-native")
        .unwrap();
    assert!(codex_row.needs_setup && !codex_row.ready && rows[0].status.is_none());

    let mk = |id: &str, status: &str, sandbox: Option<&str>| SetupHost {
        host_id: id.into(),
        name: id.into(),
        status: status.into(),
        sandbox_provider: sandbox.map(str::to_owned),
        ..SetupHost::default()
    };
    let ordered = ordered_hosts(vec![
        mk("a", "offline", None),
        mk("b", "online", Some("modal")),
        mk("c", "online", None),
    ]);
    assert_eq!(
        ordered
            .iter()
            .map(|h| h.host_id.as_str())
            .collect::<Vec<_>>(),
        ["c", "b", "a"]
    );

    assert_eq!(
        acknowledged_availability(&json!({"configured_harnesses": {"codex-native": true}}))
            .unwrap()
            .get("codex-native"),
        Some(&HarnessAvailability::Ready)
    );
    assert!(acknowledged_availability(&json!({"object": "harness_install"})).is_err());

    let defs = harness_definitions(&json!({
        "data": [{"id": "codex", "label": "Codex CLI", "setup_steps": []}],
        "setup_steps": {
            "codex": [{"kind": "install", "title": "Install", "detail": "", "action": "install"}],
            "codex-native": [{"kind": "auth", "title": "Sign in", "detail": "", "action": "auth", "command": "codex login", "status_key": "authed"}]
        }
    }))
    .unwrap();
    assert_eq!(
        (defs[0].setup_steps.len(), defs[1].id.as_str()),
        (1, "codex-native")
    );
    assert!(harness_definitions(&json!({"setup_steps": {}})).is_err());
}
