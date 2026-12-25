// Tests for the harness setup checklist (mirrors web lib/harnessSetup.test.ts).
use super::*;
use crate::testing::{asserts, eqs, for_cases};
use serde_json::{Value, json};
fn parse(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}
fn codex() -> HarnessDefinition {
    HarnessDefinition::from_value(&parse(r#"{"id":"codex-native","label":"Codex","setup_steps":[{"kind":"install","title":"Install","detail":"","action":"install","command":null,"status_key":"installed"},{"kind":"auth","title":"Sign in","detail":"","action":"command","command":"codex login","status_key":"authed"},{"kind":"note","title":"Opt","detail":"","action":"command","command":"omni setup","status_key":null}]}"#)).unwrap()
}
fn host(avail: &Value) -> SetupHost {
    SetupHost::from_value(&json!({"host_id": "h1", "name": "Mac", "status": "online", "configured_harnesses": {"codex-native": avail}})).unwrap()
}
fn enabled() -> SetupFeatures {
    SetupFeatures::from_value(&parse(
        r#"{"features":{"harness_install":true},"installable_harnesses":["codex-native"]}"#,
    ))
    .unwrap()
}

#[test]
fn availability_and_setup_plan_follow_readiness_and_features() {
    for_cases! { (raw, want) in {
        (json!(true), HarnessAvailability::Ready); (json!("needs-auth"), HarnessAvailability::NeedsAuth);
        (json!("binary-missing"), HarnessAvailability::BinaryMissing); (json!("weird"), HarnessAvailability::Other { value: "weird".into() });
    } { assert_eq!(HarnessAvailability::from_value(&raw), want, "{raw}"); } }
    let (cx, en, off) = (codex(), enabled(), SetupFeatures::default());
    let plan = |av: Value, feat: &SetupFeatures| {
        setup_plan(Some(&cx), "codex-native", Some(&host(&av)), feat)
    };
    let (miss, auth, ready, manual, tmux) = (
        plan(json!("binary-missing"), &en),
        plan(json!("needs-auth"), &en),
        plan(json!(true), &en),
        plan(json!("binary-missing"), &off),
        plan(json!("tmux-unavailable"), &off),
    );
    eqs! {
        (miss.steps[0].control.clone(), miss.steps[1].control.clone()) => (SetupStepControl::Install, SetupStepControl::Credential { enabled: false });
        (auth.steps[0].status, auth.steps[1].control.clone()) => (SetupStepStatus::Done, SetupStepControl::Credential { enabled: true });
        manual.steps[0].control => SetupStepControl::Command { command: "omni setup".into() };
    }
    asserts! { ready.all_done; ready.steps.iter().all(|s| s.control == SetupStepControl::None); !tmux.all_done; tmux.steps.last().unwrap().kind == "tmux"; setup_plan(None, "goose-native", None, &en).needs_omni_setup; }
}

#[test]
fn credentials_inventory_host_ordering_and_definitions() {
    let mut offline = host(&json!("binary-missing"));
    offline.status = "offline".into();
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
    let rows = inventory(Some(&host(&json!("needs-auth"))));
    let cx = rows
        .iter()
        .find(|r| r.harness.harness == "codex-native")
        .unwrap();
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
    let ack = acknowledged_availability(&json!({"configured_harnesses": {"codex-native": true}}))
        .unwrap();
    let defs = harness_definitions(&parse(r#"{"data":[{"id":"codex","label":"Codex CLI","setup_steps":[]}],"setup_steps":{"codex":[{"kind":"install","title":"Install","detail":"","action":"install"}],"codex-native":[{"kind":"auth","title":"Sign in","detail":"","action":"auth","command":"codex login","status_key":"authed"}]}}"#)).unwrap();
    eqs! {
        (adoptable_credential("codex-native", &det).map(|f| f.family), adoptable_credential("claude-native", &det[1..])) => (Some("openai".into()), None);
        credential_body(&CredentialInput::Key { secret: " sk-1 ".into() }) => Ok(json!({"kind": "key", "secret": "sk-1"}));
        credential_body(&CredentialInput::Gateway { base_url: "https://openrouter.ai/api/v1".into(), secret: "k".into() }) => Ok(json!({"kind": "gateway", "base_url": "https://openrouter.ai/api/v1", "secret": "k"}));
        ordered.iter().map(|h| h.host_id.as_str()).collect::<Vec<_>>() => ["c", "b", "a"];
        (ack.get("codex-native"), defs[0].setup_steps.len(), defs[1].id.as_str()) => (Some(&HarnessAvailability::Ready), 1, "codex-native");
    }
    asserts! {
        !installable(&enabled(), "codex-native", Some(&offline)); !authable(&enabled(), "codex-native", Some(&offline));
        credential_body(&CredentialInput::Key { secret: " ".into() }).is_err();
        credential_body(&CredentialInput::Gateway { base_url: "ftp://x".into(), secret: "k".into() }).is_err();
        cx.needs_setup; !cx.ready;
    }
}
