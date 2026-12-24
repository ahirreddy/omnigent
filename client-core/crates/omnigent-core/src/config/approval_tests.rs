//! Approval-mode vocabulary tests mirroring the server's validation lists.

use std::collections::BTreeMap;

use omnigent_protocol::Field::{self, Absent, Null, Present};

use super::*;

const CLAUDE: &str = "claude-code-native-ui";
const CODEX: &str = "codex-native-ui";

fn cfg(wrapper: &str, mode: Option<&str>) -> SessionConfiguration {
    let approval_mode = mode.map(str::to_owned);
    SessionConfiguration {
        wrapper: Some(wrapper.into()),
        approval_mode,
        ..SessionConfiguration::default()
    }
}

fn values(menu: &ApprovalModeMenu) -> Vec<&str> {
    menu.options.iter().map(|opt| opt.value.as_str()).collect()
}

fn words(raw: &str) -> Vec<String> {
    raw.split(' ').map(String::from).collect()
}

fn labels(pairs: &[(&str, &str)]) -> Field<BTreeMap<String, String>> {
    let mut map = BTreeMap::new();
    for (key, val) in pairs {
        map.insert((*key).into(), (*val).into());
    }
    Present(map)
}

#[test]
fn approval_menus_and_reported_modes_follow_wrapper_vocabularies() {
    let claude = approval_mode_menu(&cfg(CLAUDE, Some("default"))).unwrap();
    assert_eq!(claude.field, ApprovalModeField::PermissionMode);
    assert_eq!(values(&claude), ["default", "acceptEdits", "plan", "auto"]);
    assert_eq!(claude.next().unwrap().value, "acceptEdits");
    let codex = approval_mode_menu(&cfg(CODEX, Some("approve-for-me"))).unwrap();
    assert_eq!(codex.field, ApprovalModeField::ApprovalMode);
    assert_eq!(
        values(&codex),
        ["ask-for-approval", "approve-for-me", "full-access"]
    );
    assert_eq!(codex.selected_option().unwrap().title, "Auto-approve");
    assert_eq!(codex.options.last().unwrap().risk, FullAccess);
    assert_eq!(codex.next().unwrap().value, "full-access");
    let devin = approval_mode_menu(&cfg("devin-native-ui", Some("dangerous"))).unwrap();
    assert_eq!(
        values(&devin),
        ["normal", "accept-edits", "smart", "dangerous"]
    );
    assert_eq!(devin.next().unwrap().value, "normal");
    for (wrapper, mode, title) in [
        (CLAUDE, "bypassPermissions", "Full access"),
        (CODEX, "read-only", "Read only"),
        (CLAUDE, "newMode", "newMode"),
    ] {
        let menu = approval_mode_menu(&cfg(wrapper, Some(mode))).unwrap();
        let sel = menu.selected_option().unwrap();
        assert!(sel.title == title && !sel.switchable && menu.next().is_none());
    }
    let none = approval_mode_menu(&cfg(CODEX, None)).unwrap();
    assert!(none.selected_option().is_none());
    assert!(approval_mode_menu(&cfg("pi-native-ui", None)).is_none());

    let args = Present(words("--permission-mode plan"));
    let claude_lbl = labels(&[("omnigent.claude_native.permission_mode", "auto")]);
    let codex_lbl = labels(&[("omnigent.codex_native.approval_mode", "full-access")]);
    let empty = labels(&[]);
    for (wrapper, lbls, cli, want) in [
        (CLAUDE, &claude_lbl, &args, Some(Some("auto"))),
        (CLAUDE, &empty, &args, Some(Some("plan"))),
        (CLAUDE, &empty, &Absent, None),
        (CLAUDE, &empty, &Null, Some(None)),
        (CLAUDE, &Null, &Absent, Some(None)),
        (CODEX, &empty, &args, Some(None)),
        (CODEX, &codex_lbl, &Absent, Some(Some("full-access"))),
    ] {
        let got = reported_approval_mode(Some(wrapper), lbls, cli);
        assert_eq!(got, want.map(|opt| opt.map(str::to_owned)));
    }
}

#[test]
fn launch_modes_and_steering_support_match_harness_capabilities() {
    let claude = launch_approval_mode_menu(Some(CLAUDE)).unwrap();
    assert_eq!(claude.selected.as_deref(), Some("default"));
    assert!(values(&claude).contains(&"bypassPermissions"));
    assert!(launch_approval_args(Some(CLAUDE), "default").is_none());
    let bypass = words("--permission-mode bypassPermissions");
    assert_eq!(
        launch_approval_args(Some(CLAUDE), "bypassPermissions"),
        Some(bypass)
    );
    let codex = launch_approval_mode_menu(Some(CODEX)).unwrap();
    let want = "ask-for-approval approve-for-me read-only full-access bypass";
    assert_eq!(values(&codex).join(" "), want);
    assert!(launch_approval_args(Some(CODEX), "bypass").is_none());
    assert!(is_codex_bypass(Some(CODEX), Some("bypass")));
    assert!(!is_codex_bypass(Some("devin-native-ui"), Some("bypass")));
    let full = words("--sandbox danger-full-access --ask-for-approval never");
    assert_eq!(launch_approval_args(Some(CODEX), "full-access"), Some(full));
    assert!(launch_approval_args(Some(CODEX), "approve-for-me").is_some());
    assert!(launch_approval_mode_menu(Some("pi-native-ui")).is_none());
    let steer = |harness: &str| {
        let item = SessionConfiguration {
            harness: Some(harness.into()),
            ..SessionConfiguration::default()
        };
        item.supports_steering()
    };
    assert!(steer("codex-native") && steer("native-claude") && !steer("claude-sdk"));
}
