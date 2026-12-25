//! Approval-mode vocabulary tests mirroring the server's validation lists.

use super::*;
use crate::testing::{asserts, eqs, for_cases};
use omnigent_protocol::Field::{Absent, Null, Present};
use std::collections::BTreeMap;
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
    let codex = approval_mode_menu(&cfg(CODEX, Some("approve-for-me"))).unwrap();
    let devin = approval_mode_menu(&cfg("devin-native-ui", Some("dangerous"))).unwrap();
    let bypass = approval_mode_menu(&cfg(CLAUDE, Some("bypassPermissions"))).unwrap();
    let args = Present(words("--permission-mode plan"));
    let cl_lbl = Present(BTreeMap::from([(
        "omnigent.claude_native.permission_mode".into(),
        "auto".into(),
    )]));
    let empty = Present(BTreeMap::new());
    for_cases! { (wrapper, lbls, cli, want) in {
        (CLAUDE, &cl_lbl, &args, Some(Some("auto"))); (CLAUDE, &empty, &args, Some(Some("plan")));
        (CLAUDE, &empty, &Absent, None); (CLAUDE, &empty, &Null, Some(None)); (CODEX, &empty, &args, Some(None));
    } { assert_eq!(reported_approval_mode(Some(wrapper), lbls, cli), want.map(|o| o.map(str::to_owned))); } }
    let steer = |h: &str| {
        SessionConfiguration {
            harness: Some(h.into()),
            ..SessionConfiguration::default()
        }
        .supports_steering()
    };
    eqs! {
        (claude.field, claude.next().unwrap().value.as_str()) => (ApprovalModeField::PermissionMode, "acceptEdits");
        values(&claude) => ["default", "acceptEdits", "plan", "auto"];
        values(&codex) => ["ask-for-approval", "approve-for-me", "full-access"];
        (codex.options.last().unwrap().risk, devin.next().unwrap().value.as_str()) => (FullAccess, "normal");
        launch_approval_args(Some(CLAUDE), "bypassPermissions") => Some(words("--permission-mode bypassPermissions"));
        launch_approval_args(Some(CODEX), "full-access") => Some(words("--sandbox danger-full-access --ask-for-approval never"));
    }
    asserts! { !bypass.selected_option().unwrap().switchable; bypass.next().is_none(); approval_mode_menu(&cfg("pi-native-ui", None)).is_none(); launch_approval_args(Some(CLAUDE), "default").is_none(); launch_approval_args(Some(CODEX), "bypass").is_none(); is_codex_bypass(Some(CODEX), Some("bypass")); steer("codex-native"); steer("native-claude"); !steer("claude-sdk"); }
}
