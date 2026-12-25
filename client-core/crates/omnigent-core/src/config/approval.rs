//! Approval modes: each native harness's permission vocabulary under one set of clear names.

use std::collections::BTreeMap;

use omnigent_protocol::Field;

use super::session::SessionConfiguration;
use crate::macros::{build, fmt, lut, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    const CLAUDE_WRAPPER: &str = "claude-code-native-ui";
    const CODEX_WRAPPER: &str = "codex-native-ui";
    const DEVIN_WRAPPER: &str = "devin-native-ui";
    pub(crate) const PERMISSION_MODE_LABEL: &str = "omnigent.claude_native.permission_mode";
    pub(crate) const APPROVAL_MODE_LABEL: &str = "omnigent.codex_native.approval_mode";
    const PERMISSION_MODE_FLAG: &str = "--permission-mode";
    pub const CODEX_BYPASS_MODE_VALUE: &str = "bypass" => "Codex launch-only bypass approvals & sandbox.";
    pub const CODEX_BYPASS_LABEL: &str = "omnigent.codex_native.bypass_sandbox" => "Label launching Codex with `--dangerously-bypass-approvals-and-sandbox`.";
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ApprovalRisk { ReadOnly, Ask, AutoEdit, AutoApprove, FullAccess }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum ApprovalModeField { PermissionMode, ApprovalMode }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ApprovalModeOption { pub value: String, pub title: String, pub harness_title: String, pub description: String, pub risk: ApprovalRisk, pub switchable: bool }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct ApprovalModeMenu { pub harness: String, pub field: ApprovalModeField, pub options: Vec<ApprovalModeOption>, pub selected: Option<String> }
    struct Mode { value: &'static str, title: &'static str, harness_title: &'static str, description: &'static str, risk: ApprovalRisk, switchable: bool }
    struct Vocabulary { harness: &'static str, field: ApprovalModeField, label: &'static str, launch_flag: Option<&'static str>, modes: &'static [Mode] }
}

use ApprovalRisk::{Ask, AutoApprove, AutoEdit, FullAccess, ReadOnly};

macro_rules! modes {
    ($($const_name:ident = [$(($v:expr, $t:expr, $h:expr, $d:expr, $r:expr, $s:expr)),+ $(,)?];)+) => {
        $(const $const_name: &[Mode] = &[$(Mode { value: $v, title: $t, harness_title: $h, description: $d, risk: $r, switchable: $s }),+];)+
    };
}
modes! {
    CLAUDE_MODES = [
        ("default", "Ask first", "Manual", "Asks before edits and commands", Ask, true),
        ("acceptEdits", "Auto-edit", "Accept edits", "Applies file edits without asking; commands still ask", AutoEdit, true),
        ("plan", "Plan only", "Plan", "Plans and reads; makes no edits", ReadOnly, true),
        ("auto", "Auto-approve", "Auto", "Runs without asking; a classifier blocks risky actions", AutoApprove, true),
        ("dontAsk", "Pre-approved only", "Don't ask", "Declines anything not pre-approved", Ask, false),
        ("bypassPermissions", "Full access", "Bypass permissions", "Runs everything without asking or safety checks", FullAccess, false),
    ];
    CODEX_MODES = [
        ("ask-for-approval", "Auto-edit", "Ask for approval", "Edits and runs in the workspace; asks before network access or outside edits", AutoEdit, true),
        ("approve-for-me", "Auto-approve", "Approve for me", "Asks only for actions it detects as unsafe", AutoApprove, true),
        ("full-access", "Full access", "Full Access", "Edits any file and uses the internet without asking", FullAccess, true),
        ("read-only", "Read only", "Read Only", "Reads files; asks before edits, commands or network access", ReadOnly, false),
    ];
    DEVIN_MODES = [
        ("normal", "Ask first", "Normal", "Runs read-only tools; asks for anything else", Ask, true),
        ("accept-edits", "Auto-edit", "Accept edits", "Also applies edits in the workspace without asking", AutoEdit, true),
        ("smart", "Auto-approve", "Smart", "Also runs actions a fast model judges safe", AutoApprove, true),
        ("dangerous", "Full access", "Dangerous", "Runs every tool without asking", FullAccess, true),
        ("auto", "Ask first", "Normal", "Runs read-only tools; asks for anything else", Ask, false),
        ("bypass", "Full access", "Dangerous", "Runs every tool without asking", FullAccess, false),
    ];
}

const CODEX_BYPASS_MODE: Mode = Mode {
    value: CODEX_BYPASS_MODE_VALUE,
    title: "Bypass approvals & sandbox",
    harness_title: "Bypass approvals & sandbox",
    description: "Runs Codex with no approval prompts and no command sandbox",
    risk: FullAccess,
    switchable: false,
};

const CODEX_LAUNCH_PRESETS: [(&str, &[&str]); 4] = [
    (
        "ask-for-approval",
        &[
            "--sandbox",
            "workspace-write",
            "--ask-for-approval",
            "on-request",
            "-c",
            "approvals_reviewer=\"user\"",
        ],
    ),
    (
        "approve-for-me",
        &[
            "--sandbox",
            "workspace-write",
            "--ask-for-approval",
            "on-request",
            "-c",
            "approvals_reviewer=\"auto_review\"",
        ],
    ),
    (
        "read-only",
        &["--sandbox", "read-only", "--ask-for-approval", "on-request"],
    ),
    (
        "full-access",
        &[
            "--sandbox",
            "danger-full-access",
            "--ask-for-approval",
            "never",
        ],
    ),
];

impl ApprovalModeField {
    methods! {
        #[must_use] pub const fn wire_name(self) -> &'static str => "The wire name." {
            lut! { self; Self::PermissionMode => "permission_mode"; Self::ApprovalMode => "approval_mode"; }
        }
    }
}

impl ApprovalModeMenu {
    methods! {
        #[must_use] pub fn selected_option(&self) -> Option<&ApprovalModeOption> => "The selected option." {
            let sel = self.selected.as_deref()?;
            self.options.iter().find(|o| o.value == sel)
        }
        #[must_use] pub fn next(&self) -> Option<&ApprovalModeOption> => "Next switchable mode, wrapping." {
            let cur = self.selected_option().filter(|o| o.switchable)?;
            let sw: Vec<_> = self.options.iter().filter(|o| o.switchable).collect();
            let idx = sw.iter().position(|o| o.value == cur.value)?;
            let next = *sw.get((idx + 1) % sw.len())?;
            (next.value != cur.value).then_some(next)
        }
    }
}

methods! {
    fn vocabulary(wrapper: Option<&str>) -> Option<Vocabulary> {
        Some(lut! { wrapper?;
            CLAUDE_WRAPPER => build! { Vocabulary { harness: "Claude Code", field: ApprovalModeField::PermissionMode, label: PERMISSION_MODE_LABEL, launch_flag: Some(PERMISSION_MODE_FLAG), modes: CLAUDE_MODES } };
            CODEX_WRAPPER => build! { Vocabulary { harness: "Codex", field: ApprovalModeField::ApprovalMode, label: APPROVAL_MODE_LABEL, launch_flag: None, modes: CODEX_MODES } };
            DEVIN_WRAPPER => build! { Vocabulary { harness: "Devin", field: ApprovalModeField::PermissionMode, label: PERMISSION_MODE_LABEL, launch_flag: Some(PERMISSION_MODE_FLAG), modes: DEVIN_MODES } };
            _ => return None;
        })
    }
    fn option(m: &Mode) -> ApprovalModeOption {
        build! { ApprovalModeOption { value: m.value.to_owned(), title: m.title.to_owned(), harness_title: m.harness_title.to_owned(), description: m.description.to_owned(), risk: m.risk, switchable: m.switchable } }
    }
    #[must_use] pub fn approval_mode_menu(configuration: &SessionConfiguration) -> Option<ApprovalModeMenu> => "Approval-mode menu for `configuration`." {
        let vocab = vocabulary(configuration.wrapper.as_deref())?;
        let selected = configuration.approval_mode.clone();
        let mut options: Vec<_> = vocab.modes.iter().filter(|m| m.switchable).map(option).collect();
        if let Some(v) = selected.as_deref() && !options.iter().any(|o| o.value == v) {
            options.push(vocab.modes.iter().find(|m| m.value == v).map_or_else(
                || build! { ApprovalModeOption { value: v.to_owned(), title: v.to_owned(), harness_title: v.to_owned(), description: fmt! { "{} reports this mode", vocab.harness }, risk: Ask, switchable: false } },
                option,
            ));
        }
        Some(build! { ApprovalModeMenu { harness: vocab.harness.to_owned(), field: vocab.field, options, selected } })
    }
    #[must_use] pub fn reported_approval_mode(wrapper: Option<&str>, labels: &Field<BTreeMap<String, String>>, launch_args: &Field<Vec<String>>) -> Option<Option<String>> => "Reported approval mode from labels and launch args." {
        let Some(vocab) = vocabulary(wrapper) else { return Some(None); };
        if let Some(v) = labels.value().and_then(|l| l.get(vocab.label)).filter(|v| !v.is_empty()) { return Some(Some(v.clone())); }
        lut! { launch_args;
            Field::Present(args) => Some(vocab.launch_flag.and_then(|flag| args.iter().position(|a| a == flag).and_then(|i| args.get(i + 1)).cloned()));
            Field::Null => Some(None);
            Field::Absent => lut! { labels; Field::Null => Some(None); Field::Absent | Field::Present(_) => None; };
        }
    }
    #[must_use] pub fn launch_approval_mode_menu(wrapper: Option<&str>) -> Option<ApprovalModeMenu> => "Approval modes a new session can launch in." {
        let vocab = vocabulary(wrapper)?;
        let options: Vec<_> = lut! { wrapper?;
            CODEX_WRAPPER => CODEX_LAUNCH_PRESETS.iter().filter_map(|(v, _)| vocab.modes.iter().find(|m| m.value == *v)).chain(std::iter::once(&CODEX_BYPASS_MODE)).map(option).collect();
            _ => vocab.modes.iter().map(option).collect();
        };
        let selected = options.first().map(|o| o.value.clone());
        let options = options.into_iter().map(|o| build! { ApprovalModeOption { switchable: true, ..o } }).collect();
        Some(build! { ApprovalModeMenu { harness: vocab.harness.to_owned(), field: vocab.field, options, selected } })
    }
    #[must_use] pub fn is_codex_bypass(wrapper: Option<&str>, mode: Option<&str>) -> bool => "Whether `mode` is Codex's bypass." {
        wrapper == Some(CODEX_WRAPPER) && mode == Some(CODEX_BYPASS_MODE_VALUE)
    }
    #[must_use] pub fn launch_approval_args(wrapper: Option<&str>, mode: &str) -> Option<Vec<String>> => "`terminal_launch_args` for `mode`, or `None` for default." {
        let menu = launch_approval_mode_menu(wrapper)?;
        (menu.selected.as_deref() != Some(mode)).then(|| explicit_launch_approval_args(wrapper, mode)).flatten()
    }
    pub(crate) fn explicit_launch_approval_args(wrapper: Option<&str>, mode: &str) -> Option<Vec<String>> {
        if !launch_approval_mode_menu(wrapper)?.options.iter().any(|o| o.value == mode) { return None; }
        Some(lut! { wrapper?;
            CODEX_WRAPPER => CODEX_LAUNCH_PRESETS.iter().find(|(v, _)| *v == mode)?.1.iter().map(|a| (*a).to_owned()).collect();
            _ => vec![PERMISSION_MODE_FLAG.to_owned(), mode.to_owned()];
        })
    }
}

#[cfg(test)]
#[path = "approval_tests.rs"]
mod tests;
