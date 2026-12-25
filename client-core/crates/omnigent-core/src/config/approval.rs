//! Approval modes: each native harness's own permission vocabulary, under one set of clear names.

use std::collections::BTreeMap;

use omnigent_protocol::Field;

use super::session::SessionConfiguration;
use crate::macros::{pub_enums, pub_structs};

pub_enums! {
    /// How much a mode lets the agent do without asking, lowest first.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum ApprovalRisk {
        ReadOnly => "Reads and plans only.",
        Ask => "Asks before edits and commands.",
        AutoEdit => "Applies edits without asking.",
        AutoApprove => "Runs what it judges safe without asking.",
        FullAccess => "Runs everything without asking.",
    }
    /// The `PATCH /v1/sessions/{id}` field that switches the mode.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
    pub enum ApprovalModeField {
        PermissionMode => "`permission_mode` (Claude Code, Devin).",
        ApprovalMode => "`approval_mode` (Codex).",
    }
}

impl ApprovalModeField {
    /// The wire name.
    #[must_use]
    pub const fn wire_name(self) -> &'static str {
        match self {
            Self::PermissionMode => "permission_mode",
            Self::ApprovalMode => "approval_mode",
        }
    }
}

pub_structs! {
    /// One mode.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct ApprovalModeOption {
        pub value: String => "The wire value.",
        pub title: String => "The clear name, for example `Ask first`.",
        pub harness_title: String => "The harness's own name, for example `Manual`.",
        pub description: String => "What it allows.",
        pub risk: ApprovalRisk => "How much it allows.",
        pub switchable: bool => "A running session can be switched into it.",
    }
    /// A session's approval modes and the current one.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    pub struct ApprovalModeMenu {
        pub harness: String => "The harness display label, for example `Codex`.",
        pub field: ApprovalModeField => "The field that switches it.",
        pub options: Vec<ApprovalModeOption> => "The switchable modes in the harness's order, then the current mode when it is not switchable.",
        pub selected: Option<String> => "The current wire value; `None` when the session has not reported it.",
    }
}

impl ApprovalModeMenu {
    /// The selected option.
    #[must_use]
    pub fn selected_option(&self) -> Option<&ApprovalModeOption> {
        let selected = self.selected.as_deref()?;
        self.options.iter().find(|option| option.value == selected)
    }

    /// The switchable mode after the current one, wrapping (shift+tab).
    #[must_use]
    pub fn next(&self) -> Option<&ApprovalModeOption> {
        let current = self.selected_option().filter(|option| option.switchable)?;
        let switchable: Vec<&ApprovalModeOption> = self
            .options
            .iter()
            .filter(|option| option.switchable)
            .collect();
        let index = switchable
            .iter()
            .position(|option| option.value == current.value)?;
        let next = *switchable.get((index + 1) % switchable.len())?;
        (next.value != current.value).then_some(next)
    }
}

const CLAUDE_WRAPPER: &str = "claude-code-native-ui";
const CODEX_WRAPPER: &str = "codex-native-ui";
const DEVIN_WRAPPER: &str = "devin-native-ui";

pub(crate) const PERMISSION_MODE_LABEL: &str = "omnigent.claude_native.permission_mode";
pub(crate) const APPROVAL_MODE_LABEL: &str = "omnigent.codex_native.approval_mode";
const PERMISSION_MODE_FLAG: &str = "--permission-mode";

struct Mode {
    value: &'static str,
    title: &'static str,
    harness_title: &'static str,
    description: &'static str,
    risk: ApprovalRisk,
    switchable: bool,
}

macro_rules! modes {
    ($($const_name:ident = [$(($v:expr, $t:expr, $h:expr, $d:expr, $r:expr, $s:expr)),+ $(,)?];)+) => {
        $(const $const_name: &[Mode] = &[
            $(Mode { value: $v, title: $t, harness_title: $h, description: $d, risk: $r, switchable: $s }),+
        ];)+
    };
}

use ApprovalRisk::{Ask, AutoApprove, AutoEdit, FullAccess, ReadOnly};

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

struct Vocabulary {
    harness: &'static str,
    field: ApprovalModeField,
    label: &'static str,
    launch_flag: Option<&'static str>,
    modes: &'static [Mode],
}

fn vocabulary(wrapper: Option<&str>) -> Option<Vocabulary> {
    Some(match wrapper? {
        CLAUDE_WRAPPER => Vocabulary {
            harness: "Claude Code",
            field: ApprovalModeField::PermissionMode,
            label: PERMISSION_MODE_LABEL,
            launch_flag: Some(PERMISSION_MODE_FLAG),
            modes: CLAUDE_MODES,
        },
        CODEX_WRAPPER => Vocabulary {
            harness: "Codex",
            field: ApprovalModeField::ApprovalMode,
            label: APPROVAL_MODE_LABEL,
            launch_flag: None,
            modes: CODEX_MODES,
        },
        DEVIN_WRAPPER => Vocabulary {
            harness: "Devin",
            field: ApprovalModeField::PermissionMode,
            label: PERMISSION_MODE_LABEL,
            launch_flag: Some(PERMISSION_MODE_FLAG),
            modes: DEVIN_MODES,
        },
        _ => return None,
    })
}

fn option(mode: &Mode) -> ApprovalModeOption {
    ApprovalModeOption {
        value: mode.value.to_owned(),
        title: mode.title.to_owned(),
        harness_title: mode.harness_title.to_owned(),
        description: mode.description.to_owned(),
        risk: mode.risk,
        switchable: mode.switchable,
    }
}

/// The approval-mode menu for `configuration`, or `None` when its harness has no live switch.
#[must_use]
pub fn approval_mode_menu(configuration: &SessionConfiguration) -> Option<ApprovalModeMenu> {
    let vocabulary = vocabulary(configuration.wrapper.as_deref())?;
    let selected = configuration.approval_mode.clone();
    let mut options: Vec<ApprovalModeOption> = vocabulary
        .modes
        .iter()
        .filter(|mode| mode.switchable)
        .map(option)
        .collect();
    if let Some(value) = selected.as_deref()
        && !options.iter().any(|option| option.value == value)
    {
        options.push(
            vocabulary
                .modes
                .iter()
                .find(|mode| mode.value == value)
                .map_or_else(
                    || ApprovalModeOption {
                        value: value.to_owned(),
                        title: value.to_owned(),
                        harness_title: value.to_owned(),
                        description: format!("{} reports this mode", vocabulary.harness),
                        risk: Ask,
                        switchable: false,
                    },
                    option,
                ),
        );
    }
    Some(ApprovalModeMenu {
        harness: vocabulary.harness.to_owned(),
        field: vocabulary.field,
        options,
        selected,
    })
}

/// The mode a session reports through its labels and launch arguments, for `wrapper`.
#[must_use]
pub fn reported_approval_mode(
    wrapper: Option<&str>,
    labels: &Field<BTreeMap<String, String>>,
    launch_args: &Field<Vec<String>>,
) -> Option<Option<String>> {
    let Some(vocabulary) = vocabulary(wrapper) else {
        return Some(None);
    };
    if let Some(value) = labels
        .value()
        .and_then(|labels| labels.get(vocabulary.label))
        .filter(|value| !value.is_empty())
    {
        return Some(Some(value.clone()));
    }
    match launch_args {
        Field::Present(args) => Some(vocabulary.launch_flag.and_then(|flag| {
            args.iter()
                .position(|arg| arg == flag)
                .and_then(|index| args.get(index + 1))
                .cloned()
        })),
        Field::Null => Some(None),
        Field::Absent => match labels {
            Field::Null => Some(None),
            Field::Absent | Field::Present(_) => None,
        },
    }
}

/// The approval modes a new session can launch in for `wrapper`, the default selected; `None` when the harness takes no launch mode.
#[must_use]
pub fn launch_approval_mode_menu(wrapper: Option<&str>) -> Option<ApprovalModeMenu> {
    let vocabulary = vocabulary(wrapper)?;
    let options: Vec<ApprovalModeOption> = match wrapper? {
        // Codex launches from its `/permissions` presets, which only some live modes match.
        // Bypass is a launch flag, not a preset, so it is offered only here.
        CODEX_WRAPPER => CODEX_LAUNCH_PRESETS
            .iter()
            .filter_map(|(value, _)| vocabulary.modes.iter().find(|mode| mode.value == *value))
            .chain(std::iter::once(&CODEX_BYPASS_MODE))
            .map(option)
            .collect(),
        _ => vocabulary.modes.iter().map(option).collect(),
    };
    let selected = options.first().map(|option| option.value.clone());
    Some(ApprovalModeMenu {
        harness: vocabulary.harness.to_owned(),
        field: vocabulary.field,
        options: options
            .into_iter()
            .map(|option| ApprovalModeOption {
                switchable: true,
                ..option
            })
            .collect(),
        selected,
    })
}

/// Codex's launch-only "Bypass approvals & sandbox": no approval prompts and no command sandbox.
pub const CODEX_BYPASS_MODE_VALUE: &str = "bypass";

/// The label that launches Codex with `--dangerously-bypass-approvals-and-sandbox`.
pub const CODEX_BYPASS_LABEL: &str = "omnigent.codex_native.bypass_sandbox";

const CODEX_BYPASS_MODE: Mode = Mode {
    value: CODEX_BYPASS_MODE_VALUE,
    title: "Bypass approvals & sandbox",
    harness_title: "Bypass approvals & sandbox",
    description: "Runs Codex with no approval prompts and no command sandbox",
    risk: FullAccess,
    switchable: false,
};

/// Whether `mode` is Codex's bypass for a session of `wrapper`, which a launch sends as [`CODEX_BYPASS_LABEL`] instead of flags.
#[must_use]
pub fn is_codex_bypass(wrapper: Option<&str>, mode: Option<&str>) -> bool {
    wrapper == Some(CODEX_WRAPPER) && mode == Some(CODEX_BYPASS_MODE_VALUE)
}

macro_rules! presets {
    ($(($name:literal, [$($arg:literal),+])),+ $(,)?) => {
        [$(($name, { const ARGS: &[&str] = &[$($arg),+]; ARGS })),+]
    };
}

const CODEX_LAUNCH_PRESETS: [(&str, &[&str]); 4] = presets! {
    ("ask-for-approval", ["--sandbox", "workspace-write", "--ask-for-approval", "on-request", "-c", "approvals_reviewer=\"user\""]),
    ("approve-for-me", ["--sandbox", "workspace-write", "--ask-for-approval", "on-request", "-c", "approvals_reviewer=\"auto_review\""]),
    ("read-only", ["--sandbox", "read-only", "--ask-for-approval", "on-request"]),
    ("full-access", ["--sandbox", "danger-full-access", "--ask-for-approval", "never"]),
};

/// The `terminal_launch_args` that start `wrapper` in `mode`; `None` for the harness default, a harness without launch modes, or a mode it does not offer at launch.
#[must_use]
pub fn launch_approval_args(wrapper: Option<&str>, mode: &str) -> Option<Vec<String>> {
    let menu = launch_approval_mode_menu(wrapper)?;
    if menu.selected.as_deref() == Some(mode) {
        return None;
    }
    explicit_launch_approval_args(wrapper, mode)
}

pub(crate) fn explicit_launch_approval_args(
    wrapper: Option<&str>,
    mode: &str,
) -> Option<Vec<String>> {
    let menu = launch_approval_mode_menu(wrapper)?;
    if !menu.options.iter().any(|option| option.value == mode) {
        return None;
    }
    let args: Vec<String> = match wrapper? {
        CODEX_WRAPPER => CODEX_LAUNCH_PRESETS
            .iter()
            .find(|(value, _)| *value == mode)?
            .1
            .iter()
            .map(|arg| (*arg).to_owned())
            .collect(),
        _ => vec![PERMISSION_MODE_FLAG.to_owned(), mode.to_owned()],
    };
    Some(args)
}

#[cfg(test)]
#[path = "approval_tests.rs"]
mod tests;
