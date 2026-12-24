// Tests for the harness setup checklist (mirrors web lib/harnessSetup.test.ts).
use serde_json::{Value, json};

use super::*;

fn parse(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}

fn codex() -> HarnessDefinition {
    let raw = r#"{"id":"codex-native","label":"Codex","setup_steps":[{"kind":"install","title":"Install Codex","detail":"We'll install Codex.","action":"install","command":null,"status_key":"installed"},{"kind":"auth","title":"Sign in","detail":"Sign in to Codex.","action":"command","command":"codex login","status_key":"authed"},{"kind":"note","title":"Optional","detail":"","action":"command","command":"omni setup","status_key":null}]}"#;
    HarnessDefinition::from_value(&parse(raw)).unwrap()
}

fn host(avail: &Value) -> SetupHost {
    let body = json!({"host_id": "h1", "name": "Mac", "status": "online", "configured_harnesses": {"codex-native": avail}});
    SetupHost::from_value(&body).unwrap()
}

fn enabled() -> SetupFeatures {
    let raw = r#"{"features":{"harness_install":true},"installable_harnesses":["codex-native"]}"#;
    SetupFeatures::from_value(&parse(raw)).unwrap()
}

#[test]
fn availability_and_setup_plan_follow_readiness_and_features() {
    for (raw, want) in [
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
        assert_eq!(HarnessAvailability::from_value(&raw), want, "{raw}");
    }

    let (cx, en, off) = (codex(), enabled(), SetupFeatures::default());
    let plan = |av: Value, feat: &SetupFeatures| {
        setup_plan(Some(&cx), "codex-native", Some(&host(&av)), feat)
    };

    let miss = plan(json!("binary-missing"), &en);
    assert_eq!(miss.steps.len(), 2);
    assert_eq!(miss.steps[0].control, SetupStepControl::Install);
    assert_eq!(
        miss.steps[1].control,
        SetupStepControl::Credential { enabled: false }
    );

    let auth = plan(json!("needs-auth"), &en);
    assert_eq!(auth.steps[0].status, SetupStepStatus::Done);
    assert_eq!(
        auth.steps[1].control,
        SetupStepControl::Credential { enabled: true }
    );

    let ready = plan(json!(true), &en);
    assert!(
        ready.all_done
            && ready
                .steps
                .iter()
                .all(|s| s.control == SetupStepControl::None)
    );

    let manual = plan(json!("binary-missing"), &off);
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

    let tmux = plan(json!("tmux-unavailable"), &off);
    assert!(!tmux.all_done && tmux.steps.last().unwrap().kind == "tmux");
    assert!(setup_plan(None, "goose-native", None, &en).needs_omni_setup);
    assert_eq!(
        step_status(Some("mystery"), Some(&HarnessAvailability::Ready)),
        SetupStepStatus::Unknown
    );
}

#[test]
fn credentials_inventory_host_ordering_and_definitions() {
    let mut offline = host(&json!("binary-missing"));
    offline.status = "offline".into();
    assert!(!installable(&enabled(), "codex-native", Some(&offline)));
    assert!(!authable(&enabled(), "codex-native", Some(&offline)));

    let det = [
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
        adoptable_credential("codex-native", &det).map(|f| f.family),
        Some("openai".into())
    );
    assert_eq!(adoptable_credential("claude-native", &det[1..]), None);

    let key_ok = credential_body(&CredentialInput::Key {
        secret: " sk-1 ".into(),
    });
    assert_eq!(key_ok, Ok(json!({"kind": "key", "secret": "sk-1"})));
    assert!(credential_body(&CredentialInput::Key { secret: " ".into() }).is_err());
    let bad_gw = CredentialInput::Gateway {
        base_url: "ftp://x".into(),
        secret: "k".into(),
    };
    assert!(credential_body(&bad_gw).is_err());
    let ok_gw = CredentialInput::Gateway {
        base_url: "https://openrouter.ai/api/v1".into(),
        secret: "k".into(),
    };
    let want_gw =
        json!({"kind": "gateway", "base_url": "https://openrouter.ai/api/v1", "secret": "k"});
    assert_eq!(credential_body(&ok_gw), Ok(want_gw));

    let rows = inventory(Some(&host(&json!("needs-auth"))));
    let cx = rows
        .iter()
        .find(|r| r.harness.harness == "codex-native")
        .unwrap();
    assert!(cx.needs_setup && !cx.ready && rows[0].status.is_none());

    let mk = |id: &str, st: &str, sbx: Option<&str>| SetupHost {
        host_id: id.into(),
        name: id.into(),
        status: st.into(),
        sandbox_provider: sbx.map(str::to_owned),
        ..SetupHost::default()
    };
    let ordered = ordered_hosts(vec![
        mk("a", "offline", None),
        mk("b", "online", Some("modal")),
        mk("c", "online", None),
    ]);
    let ids: Vec<_> = ordered.iter().map(|h| h.host_id.as_str()).collect();
    assert_eq!(ids, ["c", "b", "a"]);

    let ack = acknowledged_availability(&json!({"configured_harnesses": {"codex-native": true}}))
        .unwrap();
    assert_eq!(ack.get("codex-native"), Some(&HarnessAvailability::Ready));
    assert!(acknowledged_availability(&json!({"object": "harness_install"})).is_err());

    let defs_raw = r#"{"data":[{"id":"codex","label":"Codex CLI","setup_steps":[]}],"setup_steps":{"codex":[{"kind":"install","title":"Install","detail":"","action":"install"}],"codex-native":[{"kind":"auth","title":"Sign in","detail":"","action":"auth","command":"codex login","status_key":"authed"}]}}"#;
    let defs = harness_definitions(&parse(defs_raw)).unwrap();
    assert_eq!(
        (defs[0].setup_steps.len(), defs[1].id.as_str()),
        (1, "codex-native")
    );
    assert!(harness_definitions(&json!({"setup_steps": {}})).is_err());
}
