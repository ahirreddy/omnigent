//! Approval-mode vocabulary tests mirroring the server's validation lists.

use std::collections::BTreeMap;

use omnigent_protocol::Field::{Absent, Null, Present};

use super::*;

const CLAUDE: &str = "claude-code-native-ui";
const CODEX: &str = "codex-native-ui";

fn cfg(wrapper: &str, mode: Option<&str>) -> SessionConfiguration {
    SessionConfiguration {
        wrapper: Some(wrapper.into()),
        approval_mode: mode.map(str::to_owned),
        ..SessionConfiguration::default()
    }
}
fn values(menu: &ApprovalModeMenu) -> Vec<&str> {
    menu.options.iter().map(|opt| opt.value.as_str()).collect()
}
fn words(raw: &str) -> Vec<String> {
    raw.split(' ').map(String::from).collect()
}

#[test]
fn approval_menus_reported_and_launch_modes() {
    let claude = approval_mode_menu(&cfg(CLAUDE, Some("default"))).unwrap();
    assert_eq!(claude.field, ApprovalModeField::PermissionMode);
    assert_eq!(values(&claude), ["default", "acceptEdits", "plan", "auto"]);
    assert_eq!(claude.next().unwrap().value, "acceptEdits");
    let codex = approval_mode_menu(&cfg(CODEX, Some("approve-for-me"))).unwrap();
    assert_eq!(
        values(&codex),
        ["ask-for-approval", "approve-for-me", "full-access"]
    );
    assert_eq!(codex.options.last().unwrap().risk, FullAccess);
    let devin = approval_mode_menu(&cfg("devin-native-ui", Some("dangerous"))).unwrap();
    assert_eq!(devin.next().unwrap().value, "normal");
    let bypass = approval_mode_menu(&cfg(CLAUDE, Some("bypassPermissions"))).unwrap();
    assert!(!bypass.selected_option().unwrap().switchable && bypass.next().is_none());
    assert!(approval_mode_menu(&cfg("pi-native-ui", None)).is_none());

    let args = Present(words("--permission-mode plan"));
    let cl_lbl = Present(BTreeMap::from([(
        "omnigent.claude_native.permission_mode".into(),
        "auto".into(),
    )]));
    let empty = Present(BTreeMap::new());
    for (wrapper, lbls, cli, want) in [
        (CLAUDE, &cl_lbl, &args, Some(Some("auto"))),
        (CLAUDE, &empty, &args, Some(Some("plan"))),
        (CLAUDE, &empty, &Absent, None),
        (CLAUDE, &empty, &Null, Some(None)),
        (CODEX, &empty, &args, Some(None)),
    ] {
        assert_eq!(
            reported_approval_mode(Some(wrapper), lbls, cli),
            want.map(|o| o.map(str::to_owned))
        );
    }
    assert!(launch_approval_args(Some(CLAUDE), "default").is_none());
    assert_eq!(
        launch_approval_args(Some(CLAUDE), "bypassPermissions"),
        Some(words("--permission-mode bypassPermissions"))
    );
    assert!(
        launch_approval_args(Some(CODEX), "bypass").is_none()
            && is_codex_bypass(Some(CODEX), Some("bypass"))
    );
    assert_eq!(
        launch_approval_args(Some(CODEX), "full-access"),
        Some(words(
            "--sandbox danger-full-access --ask-for-approval never"
        ))
    );
    let steer = |h: &str| {
        SessionConfiguration {
            harness: Some(h.into()),
            ..SessionConfiguration::default()
        }
        .supports_steering()
    };
    assert!(steer("codex-native") && steer("native-claude") && !steer("claude-sdk"));
}
