// Tests for harness accounts, device sign-in, and host snapshots.
use super::*;
use crate::testing::{asserts, eqs};
use serde_json::{Value, json};

fn parse(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}
fn host(extra: &str) -> SetupHost {
    let mut row = json!({"host_id": "h1", "name": "Mac", "status": "online"});
    for (k, v) in parse(extra).as_object().unwrap() {
        row[k] = v.clone();
    }
    SetupHost::from_value(&row).unwrap()
}

#[test]
fn accounts_and_personal_login_commands() {
    let row = host(
        r#"{"harness_login_supported":true,"gateway_inference":{"claude-native":true},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co","plan":"plus","expired":true},"pi":{"kind":"providers","providers":[{"id":"x","label":"Anthropic","auth_type":"api_key"},{"id":"y","label":"OpenAI","auth_type":"oauth"}]}}}"#,
    );
    let codex = row.account("native-codex").unwrap();
    eqs! {
        (account_key("codex-native").as_str(), account_key("agy-native").as_str()) => ("codex", "antigravity");
        personal_login_command("codex-native", Some("ignored")).as_deref() => Some("codex login --device-auth");
        personal_login_command("claude-native", None).as_deref() => Some("claude auth login --claudeai");
        personal_login_command("pi-native", Some("pi login")) => None;
    }
    asserts! {
        row.login_supported; row.gateway("claude-native") == Some(true); codex.expired;
        codex.identity().as_deref() == Some("a@b.co \u{b7} plus");
        supports_device_login(&row, "codex-native"); !supports_device_login(&row, "claude-native");
    }
}

#[test]
fn login_flow_and_snapshot_apply() {
    let raw = r#"{"login_id":"l1","verification_url":"https://auth.openai.com/device","user_code":"ABCD-1234","expires_at":1700000000}"#;
    for bad in ["http://auth.openai.com/device", "javascript:alert(1)"] {
        assert!(LoginStart::from_value(&json!({"login_id": "l1", "verification_url": bad, "user_code": "A", "expires_at": 1})).is_err());
    }
    let st = LoginStatus::from_value(&parse(r#"{"status":"succeeded","error":null,"expired":false,"configured_harnesses":{"codex-native":true},"gateway_inference":{"pi":true},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co"}}}"#)).unwrap();
    let mut target = host(r#"{"configured_harnesses":{"codex-native":"needs-auth"}}"#);
    st.snapshot.apply(&mut target);
    eqs! {
        LoginStart::from_value(&parse(raw)).unwrap().user_code => "ABCD-1234";
        busy_login_id(&parse(r#"{"error":{"code":"login_busy","login_id":"l3"}}"#)).as_deref() => Some("l3");
        (target.availability("codex-native"), target.account("codex-native").unwrap().email.as_deref(), target.gateway("pi")) => (Some(&HarnessAvailability::Ready), Some("a@b.co"), Some(true));
    }
    asserts! { st.state == LoginState::Succeeded; st.snapshot.is_ready("codex-native"); }
}
