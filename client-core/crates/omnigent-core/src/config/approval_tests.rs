//! Approval-mode vocabulary tests mirroring the server's validation lists.

use std::collections::BTreeMap;

use omnigent_protocol::Field;

use super::*;

fn configured(wrapper: &str, mode: Option<&str>) -> SessionConfiguration {
    SessionConfiguration {
        wrapper: Some(wrapper.to_owned()),
        approval_mode: mode.map(str::to_owned),
        ..SessionConfiguration::default()
    }
}

fn values(menu: &ApprovalModeMenu) -> Vec<&str> {
    menu.options.iter().map(|o| o.value.as_str()).collect()
}

fn labels(pairs: &[(&str, &str)]) -> Field<BTreeMap<String, String>> {
    Field::Present(
        pairs
            .iter()
            .map(|(key, value)| ((*key).to_owned(), (*value).to_owned()))
            .collect(),
    )
}

#[test]
fn approval_menus_cover_claude_codex_devin_launch_only_and_unknown_modes() {
    let claude = approval_mode_menu(&configured("claude-code-native-ui", Some("default"))).unwrap();
    assert_eq!(claude.field, ApprovalModeField::PermissionMode);
    assert_eq!(values(&claude), ["default", "acceptEdits", "plan", "auto"]);
    assert_eq!(claude.next().unwrap().value, "acceptEdits");

    let codex = approval_mode_menu(&configured("codex-native-ui", Some("approve-for-me"))).unwrap();
    assert_eq!(codex.field, ApprovalModeField::ApprovalMode);
    assert_eq!(
        values(&codex),
        ["ask-for-approval", "approve-for-me", "full-access"]
    );
    assert_eq!(codex.selected_option().unwrap().title, "Auto-approve");
    assert_eq!(codex.options.last().unwrap().risk, FullAccess);
    assert_eq!(codex.next().unwrap().value, "full-access");

    let devin = approval_mode_menu(&configured("devin-native-ui", Some("dangerous"))).unwrap();
    assert_eq!(
        values(&devin),
        ["normal", "accept-edits", "smart", "dangerous"]
    );
    assert_eq!(devin.next().unwrap().value, "normal");

    // Launch-only and unknown modes display without cycling; unsupported wrappers have no menu.
    for (wrapper, mode, title) in [
        ("claude-code-native-ui", "bypassPermissions", "Full access"),
        ("codex-native-ui", "read-only", "Read only"),
        ("claude-code-native-ui", "newMode", "newMode"),
    ] {
        let menu = approval_mode_menu(&configured(wrapper, Some(mode))).unwrap();
        let selected = menu.selected_option().unwrap();
        assert_eq!(selected.title, title);
        assert!(!selected.switchable && menu.next().is_none());
    }
    assert_eq!(
        approval_mode_menu(&configured("codex-native-ui", None))
            .unwrap()
            .selected_option(),
        None
    );
    assert_eq!(approval_mode_menu(&configured("pi-native-ui", None)), None);
}

#[test]
fn reported_approval_mode_prefers_label_then_launch_flag_and_respects_null_vs_absent() {
    let claude = Some("claude-code-native-ui");
    let args = Field::Present(vec!["--permission-mode".to_owned(), "plan".to_owned()]);
    assert_eq!(
        reported_approval_mode(
            claude,
            &labels(&[("omnigent.claude_native.permission_mode", "auto")]),
            &args
        ),
        Some(Some("auto".to_owned()))
    );
    assert_eq!(
        reported_approval_mode(claude, &labels(&[]), &args),
        Some(Some("plan".to_owned()))
    );
    assert_eq!(
        reported_approval_mode(claude, &labels(&[]), &Field::Absent),
        None
    );
    assert_eq!(
        reported_approval_mode(claude, &labels(&[]), &Field::Null),
        Some(None)
    );
    assert_eq!(
        reported_approval_mode(claude, &Field::Null, &Field::Absent),
        Some(None)
    );

    // Codex ignores Claude's launch flags and reads only its label.
    let codex = Some("codex-native-ui");
    assert_eq!(
        reported_approval_mode(codex, &labels(&[]), &args),
        Some(None)
    );
    assert_eq!(
        reported_approval_mode(
            codex,
            &labels(&[("omnigent.codex_native.approval_mode", "full-access")]),
            &Field::Absent
        ),
        Some(Some("full-access".to_owned()))
    );
}

#[test]
fn launch_modes_and_steering_support_match_harness_capabilities() {
    let claude = launch_approval_mode_menu(Some("claude-code-native-ui")).unwrap();
    assert_eq!(claude.selected.as_deref(), Some("default"));
    assert!(
        claude
            .options
            .iter()
            .any(|o| o.value == "bypassPermissions")
    );
    assert_eq!(
        launch_approval_args(Some("claude-code-native-ui"), "default"),
        None
    );
    assert_eq!(
        launch_approval_args(Some("claude-code-native-ui"), "bypassPermissions"),
        Some(vec!["--permission-mode".into(), "bypassPermissions".into()])
    );

    let codex = launch_approval_mode_menu(Some("codex-native-ui")).unwrap();
    assert_eq!(
        values(&codex),
        [
            "ask-for-approval",
            "approve-for-me",
            "read-only",
            "full-access",
            "bypass"
        ]
    );
    assert_eq!(
        launch_approval_args(Some("codex-native-ui"), "bypass"),
        None
    );
    assert!(is_codex_bypass(Some("codex-native-ui"), Some("bypass")));
    assert!(!is_codex_bypass(Some("devin-native-ui"), Some("bypass")));
    assert_eq!(
        launch_approval_args(Some("codex-native-ui"), "full-access"),
        Some(
            [
                "--sandbox",
                "danger-full-access",
                "--ask-for-approval",
                "never"
            ]
            .map(String::from)
            .to_vec()
        )
    );
    assert!(launch_approval_args(Some("codex-native-ui"), "approve-for-me").is_some());
    assert_eq!(launch_approval_mode_menu(Some("pi-native-ui")), None);

    let with_harness = |h: &str| SessionConfiguration {
        harness: Some(h.to_owned()),
        ..SessionConfiguration::default()
    };
    assert!(with_harness("codex-native").supports_steering());
    assert!(with_harness("native-claude").supports_steering());
    assert!(!with_harness("claude-sdk").supports_steering());
}
