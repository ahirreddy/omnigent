// Ports of web harnessFix / HarnessFixDialog / SettingsHarnessesSection behavior.

use serde_json::{Value, json};

use super::*;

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
    assert_eq!(
        (
            account_key("codex-native").as_str(),
            account_key("agy-native").as_str()
        ),
        ("codex", "antigravity")
    );
    assert_eq!(
        fix_mode(Some(&HarnessAvailability::VersionTooLow)),
        FixMode::Update
    );
    assert_eq!(
        fix_mode(Some(&HarnessAvailability::BinaryMissing)),
        FixMode::Install
    );
    let row = host(
        r#"{"harness_login_supported":true,"gateway_inference":{"claude-native":true},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co","plan":"plus","expired":true},"pi":{"kind":"providers","providers":[{"id":"x","label":"Anthropic","auth_type":"api_key"},{"id":"y","label":"OpenAI","auth_type":"oauth"}]}}}"#,
    );
    assert!(row.login_supported && row.gateway("claude-native") == Some(true));
    let codex = row.account("native-codex").unwrap();
    assert!(codex.expired && codex.identity().as_deref() == Some("a@b.co \u{b7} plus"));
    assert_eq!(
        provider_details(row.account("pi-native").unwrap()),
        "Anthropic (API key) \u{b7} OpenAI (oauth)"
    );
    assert!(can_switch_account(&row, "codex-native") && !can_switch_account(&row, "claude-native"));
    assert!(
        supports_device_login(&row, "codex-native")
            && !supports_device_login(&row, "claude-native")
    );
    assert_eq!(
        personal_login_command("codex-native", Some("ignored"), None).as_deref(),
        Some("codex login --device-auth")
    );
    let c2 = personal_login_command("claude-native", None, Some(" o'neil@x.io "));
    assert_eq!(
        c2.as_deref(),
        Some(r#"claude auth login --claudeai --email 'o'"'"'neil@x.io'"#)
    );
    assert_eq!(
        personal_login_command("pi-native", Some("pi login"), None),
        None
    );
    let f = SetupFeatures {
        harness_install: true,
        installable_harnesses: vec!["codex-native".into(), "claude-native".into()],
    };
    let d = |raw: &str, h: &str, lbl: &str| harness_detail(&host(raw), h, lbl, &f);
    let sub = d(
        r#"{"harness_login_supported":true,"configured_harnesses":{"codex-native":true},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co","plan":"pro"}}}"#,
        "codex-native",
        "Codex",
    );
    assert!(sub.ready && sub.credential.action == Some(CredentialAction::SwitchAccount));
    let exp = d(
        r#"{"configured_harnesses":{"codex-native":"needs-auth"},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co","expired":true}}}"#,
        "codex-native",
        "Codex",
    );
    assert!(exp.credential.warning && exp.credential.action == Some(CredentialAction::SignInAgain));
    let outdated = d(
        r#"{"configured_harnesses":{"codex-native":"version-too-low"}}"#,
        "codex-native",
        "Codex",
    );
    assert_eq!(outdated.warning.unwrap().mode, FixMode::Update);
    let sbx = d(
        r#"{"sandbox_provider":"modal","configured_harnesses":{"codex-native":"needs-auth"}}"#,
        "codex-native",
        "Codex",
    );
    assert!(!sbx.can_fix && sbx.credential.action.is_none());
}

#[test]
fn login_flow_and_startup_decode_all_shapes() {
    let raw = r#"{"login_id":"l1","verification_url":"https://auth.openai.com/device","user_code":"ABCD-1234","expires_at":1700000000}"#;
    assert_eq!(
        LoginStart::from_value(&parse(raw)).unwrap().user_code,
        "ABCD-1234"
    );
    for bad in ["http://auth.openai.com/device", "javascript:alert(1)"] {
        let body =
            json!({"login_id": "l1", "verification_url": bad, "user_code": "A", "expires_at": 1});
        assert!(LoginStart::from_value(&body).is_err());
    }
    assert_eq!(
        busy_login_id(&parse(r#"{"error":{"code":"login_busy","login_id":"l3"}}"#)).as_deref(),
        Some("l3")
    );
    let ok = r#"{"status":"succeeded","error":null,"expired":false,"configured_harnesses":{"codex-native":true},"gateway_inference":{"pi":true},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co"}}}"#;
    let st = LoginStatus::from_value(&parse(ok)).unwrap();
    assert!(st.state == LoginState::Succeeded && st.snapshot.is_ready("codex-native"));
    let mut target = host(r#"{"configured_harnesses":{"codex-native":"needs-auth"}}"#);
    st.snapshot.apply(&mut target);
    assert_eq!(
        target.availability("codex-native"),
        Some(&HarnessAvailability::Ready)
    );
    assert_eq!(
        target.account("codex-native").unwrap().email.as_deref(),
        Some("a@b.co")
    );
    assert_eq!(target.gateway("pi"), Some(true));
    let full = r#"{"command":"claude","resolved_path":"/usr/local/bin/claude","command_source":"env","arg_count":2,"args":["--a",""],"configured_args":[],"environment":{"inherit":false,"variables":{"B":"2","A":"1"},"unset":["X"]}}"#;
    let s = HarnessStartup::from_value(&parse(full), "claude-native", "Mac").unwrap();
    assert!(s.found && !s.inherits_environment && s.command == "/usr/local/bin/claude");
    assert_eq!(
        s.environment,
        Some(vec![("A".into(), "1".into()), ("B".into(), "2".into())])
    );
    let leg = HarnessStartup::from_value(
        &parse(
            r#"{"command":"codex","resolved_path":null,"command_source":"config","arg_count":3}"#,
        ),
        "codex-native",
        "Box",
    )
    .unwrap();
    assert!(!leg.found && leg.host_outdated && leg.args.is_none());
}
