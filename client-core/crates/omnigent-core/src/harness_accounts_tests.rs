// Ports of web harnessFix / HarnessFixDialog / SettingsHarnessesSection behavior.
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
fn accounts_login_commands_and_harness_detail() {
    let row = host(
        r#"{"harness_login_supported":true,"gateway_inference":{"claude-native":true},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co","plan":"plus","expired":true},"pi":{"kind":"providers","providers":[{"id":"x","label":"Anthropic","auth_type":"api_key"},{"id":"y","label":"OpenAI","auth_type":"oauth"}]}}}"#,
    );
    let codex = row.account("native-codex").unwrap();
    let f = SetupFeatures {
        harness_install: true,
        installable_harnesses: vec!["codex-native".into(), "claude-native".into()],
    };
    let d = |raw: &str| harness_detail(&host(raw), "codex-native", "Codex", &f);
    let sub = d(
        r#"{"harness_login_supported":true,"configured_harnesses":{"codex-native":true},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co","plan":"pro"}}}"#,
    );
    let exp = d(
        r#"{"configured_harnesses":{"codex-native":"needs-auth"},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co","expired":true}}}"#,
    );
    let outdated = d(r#"{"configured_harnesses":{"codex-native":"version-too-low"}}"#);
    let sbx =
        d(r#"{"sandbox_provider":"modal","configured_harnesses":{"codex-native":"needs-auth"}}"#);
    eqs! {
        (account_key("codex-native").as_str(), account_key("agy-native").as_str()) => ("codex", "antigravity");
        (fix_mode(Some(&HarnessAvailability::VersionTooLow)), fix_mode(Some(&HarnessAvailability::BinaryMissing))) => (FixMode::Update, FixMode::Install);
        provider_details(row.account("pi-native").unwrap()) => "Anthropic (API key) \u{b7} OpenAI (oauth)";
        personal_login_command("codex-native", Some("ignored"), None).as_deref() => Some("codex login --device-auth");
        personal_login_command("claude-native", None, Some(" o'neil@x.io ")).as_deref() => Some(r#"claude auth login --claudeai --email 'o'"'"'neil@x.io'"#);
        personal_login_command("pi-native", Some("pi login"), None) => None;
        outdated.warning.unwrap().mode => FixMode::Update;
    }
    asserts! {
        row.login_supported; row.gateway("claude-native") == Some(true); codex.expired; codex.identity().as_deref() == Some("a@b.co \u{b7} plus");
        can_switch_account(&row, "codex-native"); !can_switch_account(&row, "claude-native");
        supports_device_login(&row, "codex-native"); !supports_device_login(&row, "claude-native");
        sub.ready; sub.credential.action == Some(CredentialAction::SwitchAccount);
        exp.credential.warning; exp.credential.action == Some(CredentialAction::SignInAgain);
        !sbx.can_fix; sbx.credential.action.is_none();
    }
}

#[test]
fn login_flow_and_startup_decode_all_shapes() {
    let raw = r#"{"login_id":"l1","verification_url":"https://auth.openai.com/device","user_code":"ABCD-1234","expires_at":1700000000}"#;
    for bad in ["http://auth.openai.com/device", "javascript:alert(1)"] {
        assert!(LoginStart::from_value(&json!({"login_id": "l1", "verification_url": bad, "user_code": "A", "expires_at": 1})).is_err());
    }
    let st = LoginStatus::from_value(&parse(r#"{"status":"succeeded","error":null,"expired":false,"configured_harnesses":{"codex-native":true},"gateway_inference":{"pi":true},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co"}}}"#)).unwrap();
    let mut target = host(r#"{"configured_harnesses":{"codex-native":"needs-auth"}}"#);
    st.snapshot.apply(&mut target);
    let s = HarnessStartup::from_value(&parse(r#"{"command":"claude","resolved_path":"/usr/local/bin/claude","command_source":"env","arg_count":2,"args":["--a",""],"configured_args":[],"environment":{"inherit":false,"variables":{"B":"2","A":"1"},"unset":["X"]}}"#), "claude-native", "Mac").unwrap();
    let leg = HarnessStartup::from_value(
        &parse(
            r#"{"command":"codex","resolved_path":null,"command_source":"config","arg_count":3}"#,
        ),
        "codex-native",
        "Box",
    )
    .unwrap();
    eqs! {
        LoginStart::from_value(&parse(raw)).unwrap().user_code => "ABCD-1234";
        busy_login_id(&parse(r#"{"error":{"code":"login_busy","login_id":"l3"}}"#)).as_deref() => Some("l3");
        (target.availability("codex-native"), target.account("codex-native").unwrap().email.as_deref(), target.gateway("pi")) => (Some(&HarnessAvailability::Ready), Some("a@b.co"), Some(true));
        s.environment => Some(vec![("A".into(), "1".into()), ("B".into(), "2".into())]);
    }
    asserts! { st.state == LoginState::Succeeded; st.snapshot.is_ready("codex-native"); s.found; !s.inherits_environment; s.command == "/usr/local/bin/claude"; !leg.found; leg.host_outdated; leg.args.is_none(); }
}
