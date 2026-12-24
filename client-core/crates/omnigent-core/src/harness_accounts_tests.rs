// Ports of web harnessFix / HarnessFixDialog / SettingsHarnessesSection behavior.

use serde_json::{Value, json};

use super::*;

fn host(extra: &Value) -> SetupHost {
    let mut row = json!({"host_id": "h1", "name": "Mac", "status": "online"});
    for (key, value) in extra.as_object().unwrap() {
        row[key] = value.clone();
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
    assert_eq!(account_key("codex-native"), "codex");
    assert_eq!(account_key("native-claude"), "claude");
    assert_eq!(account_key("agy-native"), "antigravity");
    assert_eq!(
        fix_mode(Some(&HarnessAvailability::VersionTooLow)),
        FixMode::Update
    );
    assert_eq!(
        fix_mode(Some(&HarnessAvailability::BinaryMissing)),
        FixMode::Install
    );
    assert_eq!(
        fix_mode(Some(&HarnessAvailability::NeedsAuth)),
        FixMode::Reconfigure
    );
    assert_eq!(fix_mode(None), FixMode::Reconfigure);

    let row = host(&json!({
        "harness_login_supported": true,
        "gateway_inference": {"claude-native": true, "codex-native": false},
        "harness_accounts": {
            "codex": {"kind": "chatgpt", "email": "a@b.co", "plan": "plus", "expired": true},
            "claude": {"kind": "api_key"},
            "pi": {"kind": "providers", "providers": [
                {"id": "x", "label": "Anthropic", "auth_type": "api_key"},
                {"id": "y", "label": "OpenAI", "auth_type": "oauth"}
            ]}
        }
    }));
    assert!(
        row.login_supported
            && row.gateway("claude-native") == Some(true)
            && row.gateway("pi-native").is_none()
    );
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
    assert!(!can_switch_account(
        &host(&json!({"harness_accounts": {"codex": {"kind": "chatgpt"}}})),
        "codex-native"
    ));

    assert_eq!(
        personal_login_command("codex-native", Some("ignored"), None).as_deref(),
        Some("codex login --device-auth")
    );
    assert_eq!(
        personal_login_command("claude-native", None, Some(" o'neil@x.io ")).as_deref(),
        Some(r#"claude auth login --claudeai --email 'o'"'"'neil@x.io'"#)
    );
    assert_eq!(
        personal_login_command("pi-native", Some("pi login"), None),
        None
    );
    assert_eq!(shell_argument(""), "''");
}

#[test]
fn harness_detail_reflects_readiness_credentials_and_sandbox_limits() {
    let sub = host(&json!({
        "harness_login_supported": true,
        "configured_harnesses": {"codex-native": true},
        "harness_accounts": {"codex": {"kind": "chatgpt", "email": "a@b.co", "plan": "pro"}}
    }));
    let detail = harness_detail(&sub, "codex-native", "Codex", &features());
    assert!(detail.ready && detail.warning.is_none());
    assert_eq!(
        detail.credential.action,
        Some(CredentialAction::SwitchAccount)
    );

    let providers = host(&json!({
        "configured_harnesses": {"pi": true},
        "harness_accounts": {"pi": {"kind": "providers", "providers": [{"id": "a", "label": "Alpha", "auth_type": "api"}]}}
    }));
    assert_eq!(
        harness_detail(&providers, "pi", "Pi", &features())
            .status
            .as_deref(),
        Some("Configured \u{b7} Alpha")
    );

    let expired = host(&json!({
        "configured_harnesses": {"codex-native": "needs-auth"},
        "harness_accounts": {"codex": {"kind": "chatgpt", "email": "a@b.co", "expired": true}}
    }));
    let exp = harness_detail(&expired, "codex-native", "Codex", &features());
    assert!(exp.credential.warning && exp.credential.action == Some(CredentialAction::SignInAgain));

    let missing = harness_detail(
        &host(&json!({"configured_harnesses": {"claude-native": "needs-auth"}})),
        "claude-native",
        "Claude Code",
        &features(),
    );
    assert_eq!(
        (missing.mode, missing.credential.action),
        (FixMode::Reconfigure, Some(CredentialAction::Reconfigure))
    );

    let outdated = harness_detail(
        &host(&json!({"configured_harnesses": {"codex-native": "version-too-low"}})),
        "codex-native",
        "Codex",
        &features(),
    );
    assert_eq!(outdated.warning.unwrap().mode, FixMode::Update);
    let tmux = harness_detail(
        &host(&json!({"configured_harnesses": {"codex-native": "tmux-unavailable"}})),
        "codex-native",
        "Codex",
        &features(),
    );
    assert!(tmux.warning.unwrap().message.contains("tmux"));
    let broken = harness_detail(
        &host(&json!({"configured_harnesses": {"codex-native": "spawn-failed"}})),
        "codex-native",
        "Codex",
        &features(),
    );
    assert_eq!(broken.warning.unwrap().action_label, "Reconfigure");
    let non_installable = harness_detail(
        &host(&json!({"configured_harnesses": {"goose-native": false}})),
        "goose-native",
        "Goose",
        &features(),
    );
    assert_eq!(non_installable.warning.unwrap().action_label, "Set Up");

    let sandbox = host(
        &json!({"sandbox_provider": "modal", "configured_harnesses": {"codex-native": "needs-auth"}}),
    );
    let sbx = harness_detail(&sandbox, "codex-native", "Codex", &features());
    assert!(!sbx.can_fix && sbx.credential.action.is_none());
}

#[test]
fn login_flow_validates_urls_reads_busy_errors_and_applies_snapshots() {
    let start = LoginStart::from_value(&json!({
        "login_id": "l1", "verification_url": "https://auth.openai.com/device",
        "user_code": "ABCD-1234", "expires_at": 1_700_000_000
    }))
    .unwrap();
    assert_eq!(start.user_code, "ABCD-1234");
    for bad in [
        "http://auth.openai.com/device",
        "https://",
        "javascript:alert(1)",
    ] {
        assert!(LoginStart::from_value(&json!({"login_id": "l1", "verification_url": bad, "user_code": "A", "expires_at": 1})).is_err());
    }

    assert_eq!(
        busy_login_id(&json!({"code": "login_busy", "login_id": "l2"})).as_deref(),
        Some("l2")
    );
    assert_eq!(
        busy_login_id(&json!({"error": {"code": "login_busy", "login_id": "l3"}})).as_deref(),
        Some("l3")
    );
    assert_eq!(
        busy_login_id(&json!({"code": "other", "login_id": "l4"})),
        None
    );

    let status = LoginStatus::from_value(&json!({
        "status": "succeeded", "error": null, "expired": false,
        "configured_harnesses": {"codex-native": true},
        "gateway_inference": {"pi": true},
        "harness_accounts": {"codex": {"kind": "chatgpt", "email": "a@b.co"}}
    }))
    .unwrap();
    assert_eq!(status.state, LoginState::Succeeded);
    assert!(status.snapshot.is_ready("codex-native"));
    let mut target = host(&json!({"configured_harnesses": {"codex-native": "needs-auth"}}));
    status.snapshot.apply(&mut target);
    assert_eq!(
        target.availability("codex-native"),
        Some(&HarnessAvailability::Ready)
    );
    assert_eq!(
        target.account("codex-native").unwrap().email.as_deref(),
        Some("a@b.co")
    );
    assert_eq!(target.gateway("pi"), Some(true));
    assert_eq!(
        LoginStatus::from_value(&json!({"status": "weird", "error": "x"}))
            .unwrap()
            .state,
        LoginState::Failed
    );
}

#[test]
fn startup_decodes_current_and_legacy_host_shapes() {
    let startup = HarnessStartup::from_value(
        &json!({
            "command": "claude", "resolved_path": "/usr/local/bin/claude",
            "command_source": "env", "arg_count": 2, "args": ["--a", ""],
            "configured_args": [], "environment": {
                "inherit": false, "variables": {"B": "2", "A": "1"}, "unset": ["X"]
            }
        }),
        "claude-native",
        "Mac",
    )
    .unwrap();
    assert!(startup.found && !startup.inherits_environment && !startup.host_outdated);
    assert_eq!(startup.command, "/usr/local/bin/claude");
    assert_eq!(startup.source, "From OMNIGENT_CLAUDE_PATH on Mac.");
    assert_eq!(
        startup.environment,
        Some(vec![
            ("A".to_owned(), "1".to_owned()),
            ("B".to_owned(), "2".to_owned())
        ])
    );
    assert_eq!(startup.unset, vec!["X".to_owned()]);

    let legacy = HarnessStartup::from_value(
        &json!({"command": "codex", "resolved_path": null, "command_source": "config", "arg_count": 3}),
        "codex-native",
        "Box",
    )
    .unwrap();
    assert!(
        !legacy.found
            && legacy.host_outdated
            && legacy.args.is_none()
            && legacy.environment.is_none()
    );
}
