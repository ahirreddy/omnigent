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

fn features() -> SetupFeatures {
    SetupFeatures {
        harness_install: true,
        installable_harnesses: vec!["codex-native".into(), "claude-native".into()],
    }
}

#[test]
fn account_keys_fix_modes_decoding_and_login_commands() {
    for (h, key) in [
        ("codex-native", "codex"),
        ("native-claude", "claude"),
        ("agy-native", "antigravity"),
    ] {
        assert_eq!(account_key(h), key);
    }
    for (avail, mode) in [
        (Some(HarnessAvailability::VersionTooLow), FixMode::Update),
        (Some(HarnessAvailability::BinaryMissing), FixMode::Install),
        (Some(HarnessAvailability::NeedsAuth), FixMode::Reconfigure),
        (None, FixMode::Reconfigure),
    ] {
        assert_eq!(fix_mode(avail.as_ref()), mode);
    }

    let row = host(
        r#"{"harness_login_supported":true,"gateway_inference":{"claude-native":true,"codex-native":false},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co","plan":"plus","expired":true},"claude":{"kind":"api_key"},"pi":{"kind":"providers","providers":[{"id":"x","label":"Anthropic","auth_type":"api_key"},{"id":"y","label":"OpenAI","auth_type":"oauth"}]}}}"#,
    );
    assert!(row.login_supported && row.gateway("claude-native") == Some(true));
    assert_eq!(row.gateway("pi-native"), None);
    let codex = row.account("native-codex").unwrap();
    assert!(codex.expired && codex.identity().as_deref() == Some("a@b.co \u{b7} plus"));
    let pi = provider_details(row.account("pi-native").unwrap());
    assert_eq!(pi, "Anthropic (API key) \u{b7} OpenAI (oauth)");
    assert!(can_switch_account(&row, "codex-native") && !can_switch_account(&row, "claude-native"));
    assert!(
        supports_device_login(&row, "codex-native")
            && !supports_device_login(&row, "claude-native")
    );
    let no_login = host(r#"{"harness_accounts":{"codex":{"kind":"chatgpt"}}}"#);
    assert!(!can_switch_account(&no_login, "codex-native"));

    let c1 = personal_login_command("codex-native", Some("ignored"), None);
    assert_eq!(c1.as_deref(), Some("codex login --device-auth"));
    let c2 = personal_login_command("claude-native", None, Some(" o'neil@x.io "));
    assert_eq!(
        c2.as_deref(),
        Some(r#"claude auth login --claudeai --email 'o'"'"'neil@x.io'"#)
    );
    assert_eq!(
        personal_login_command("pi-native", Some("pi login"), None),
        None
    );
    assert_eq!(shell_argument(""), "''");
}

#[test]
fn harness_detail_reflects_readiness_credentials_and_sandboxes() {
    let f = features();
    let d = |raw: &str, h: &str, lbl: &str| harness_detail(&host(raw), h, lbl, &f);

    let sub = d(
        r#"{"harness_login_supported":true,"configured_harnesses":{"codex-native":true},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co","plan":"pro"}}}"#,
        "codex-native",
        "Codex",
    );
    assert!(sub.ready && sub.warning.is_none());
    assert_eq!(sub.credential.action, Some(CredentialAction::SwitchAccount));

    let prov = d(
        r#"{"configured_harnesses":{"pi":true},"harness_accounts":{"pi":{"kind":"providers","providers":[{"id":"a","label":"Alpha","auth_type":"api"}]}}}"#,
        "pi",
        "Pi",
    );
    assert_eq!(prov.status.as_deref(), Some("Configured \u{b7} Alpha"));

    let exp = d(
        r#"{"configured_harnesses":{"codex-native":"needs-auth"},"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co","expired":true}}}"#,
        "codex-native",
        "Codex",
    );
    assert!(exp.credential.warning);
    assert_eq!(exp.credential.action, Some(CredentialAction::SignInAgain));

    let miss = d(
        r#"{"configured_harnesses":{"claude-native":"needs-auth"}}"#,
        "claude-native",
        "Claude Code",
    );
    assert_eq!(
        (miss.mode, miss.credential.action),
        (FixMode::Reconfigure, Some(CredentialAction::Reconfigure))
    );

    let outdated = d(
        r#"{"configured_harnesses":{"codex-native":"version-too-low"}}"#,
        "codex-native",
        "Codex",
    );
    assert_eq!(outdated.warning.unwrap().mode, FixMode::Update);
    let tmux = d(
        r#"{"configured_harnesses":{"codex-native":"tmux-unavailable"}}"#,
        "codex-native",
        "Codex",
    );
    assert!(tmux.warning.unwrap().message.contains("tmux"));
    let broken = d(
        r#"{"configured_harnesses":{"codex-native":"spawn-failed"}}"#,
        "codex-native",
        "Codex",
    );
    assert_eq!(broken.warning.unwrap().action_label, "Reconfigure");
    let non_inst = d(
        r#"{"configured_harnesses":{"goose-native":false}}"#,
        "goose-native",
        "Goose",
    );
    assert_eq!(non_inst.warning.unwrap().action_label, "Set Up");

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
    for bad in [
        "http://auth.openai.com/device",
        "https://",
        "javascript:alert(1)",
    ] {
        let body =
            json!({"login_id": "l1", "verification_url": bad, "user_code": "A", "expires_at": 1});
        assert!(LoginStart::from_value(&body).is_err());
    }
    for (raw, want) in [
        (r#"{"code":"login_busy","login_id":"l2"}"#, Some("l2")),
        (
            r#"{"error":{"code":"login_busy","login_id":"l3"}}"#,
            Some("l3"),
        ),
        (r#"{"code":"other","login_id":"l4"}"#, None),
    ] {
        assert_eq!(busy_login_id(&parse(raw)).as_deref(), want);
    }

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
    let weird = LoginStatus::from_value(&parse(r#"{"status":"weird","error":"x"}"#)).unwrap();
    assert_eq!(weird.state, LoginState::Failed);

    let full = r#"{"command":"claude","resolved_path":"/usr/local/bin/claude","command_source":"env","arg_count":2,"args":["--a",""],"configured_args":[],"environment":{"inherit":false,"variables":{"B":"2","A":"1"},"unset":["X"]}}"#;
    let s = HarnessStartup::from_value(&parse(full), "claude-native", "Mac").unwrap();
    assert!(s.found && !s.inherits_environment && !s.host_outdated);
    assert_eq!(s.command, "/usr/local/bin/claude");
    assert_eq!(s.source, "From OMNIGENT_CLAUDE_PATH on Mac.");
    assert_eq!(
        s.environment,
        Some(vec![("A".into(), "1".into()), ("B".into(), "2".into())])
    );
    assert_eq!(s.unset, ["X"]);

    let leg_raw =
        r#"{"command":"codex","resolved_path":null,"command_source":"config","arg_count":3}"#;
    let leg = HarnessStartup::from_value(&parse(leg_raw), "codex-native", "Box").unwrap();
    assert!(!leg.found && leg.host_outdated && leg.args.is_none() && leg.environment.is_none());
}
