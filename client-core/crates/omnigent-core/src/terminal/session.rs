//! The session's own (harness) terminal: discovery and attach permissions.

use std::collections::BTreeMap;

use super::inventory::TerminalInventory;
use super::resource::TerminalResource;
use super::rest::AttachOptions;
use crate::macros::pub_enums;

/// The session label that marks a terminal-first session.
pub const TERMINAL_UI_LABEL: &str = "omnigent.ui";
/// Its value.
pub const TERMINAL_UI_VALUE: &str = "terminal";
/// The permission level that may type into a shared PTY (`LEVEL_OWNER` in `omnigent/server/auth.py`).
pub const OWNER_LEVEL: i64 = 4;

/// Whether a session with `labels` shows its harness TUI (a Chat/Terminal switcher).
#[must_use]
pub fn is_terminal_first(labels: &BTreeMap<String, String>) -> bool {
    labels.get(TERMINAL_UI_LABEL).map(String::as_str) == Some(TERMINAL_UI_VALUE)
}

/// Whether the caller may attach interactively.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "terminal_can_type"))]
pub const fn can_type(permission_level: Option<i64>) -> bool {
    match permission_level {
        None => true,
        Some(level) => level >= OWNER_LEVEL,
    }
}

/// The attach options for a caller with `permission_level` on a session hosted by `host_id`.
#[must_use]
pub fn attach_options(permission_level: Option<i64>, host_id: Option<&str>) -> AttachOptions {
    AttachOptions {
        read_only: !can_type(permission_level),
        slice_key: host_id.filter(|id| !id.is_empty()).map(str::to_owned),
    }
}

pub_enums! {
    /// What the session's Terminal view can show.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum HarnessTerminal {
        NotTerminalFirst => "Not a terminal-first session: there is no Terminal view.",
        StartingUp => "Terminal-first, and the runner is creating the pane.",
        Unavailable => "Terminal-first, and the pane is not there (the runner is stopped or the pane exited).",
        Ready { terminal: TerminalResource => "The agent terminal resource." } => "The pane to attach to.",
    }
}

impl TerminalInventory {
    /// The session's agent terminal, if listed.
    #[must_use]
    pub fn agent_terminal(&self) -> Option<&TerminalResource> {
        self.terminals()
            .iter()
            .find(|terminal| terminal.is_agent_terminal())
    }

    /// What a session with `labels` and the runner's `terminal_pending` flag can show in its Terminal view.
    #[must_use]
    pub fn harness_terminal(
        &self,
        labels: &BTreeMap<String, String>,
        terminal_pending: bool,
    ) -> HarnessTerminal {
        if !is_terminal_first(labels) {
            return HarnessTerminal::NotTerminalFirst;
        }
        match self.agent_terminal() {
            Some(terminal) => HarnessTerminal::Ready {
                terminal: terminal.clone(),
            },
            None if terminal_pending => HarnessTerminal::StartingUp,
            None => HarnessTerminal::Unavailable,
        }
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn harness_terminal_discovery_and_typing_permissions() {
        use HarnessTerminal as H;

        let labels = |v: Option<&str>| {
            v.map(|s| BTreeMap::from([(TERMINAL_UI_LABEL.to_owned(), s.to_owned())]))
                .unwrap_or_default()
        };
        let mut inv = TerminalInventory::new("conv_1");
        let tf = labels(Some("terminal"));
        assert_eq!(
            inv.harness_terminal(&labels(None), true),
            H::NotTerminalFirst
        );
        assert_eq!(
            inv.harness_terminal(&labels(Some("chat")), true),
            H::NotTerminalFirst
        );
        assert_eq!(inv.harness_terminal(&tf, true), H::StartingUp);
        assert_eq!(inv.harness_terminal(&tf, false), H::Unavailable);
        let shell = TerminalResource::decode(json!({"id": "terminal_zsh_u-1"})).unwrap();
        let tui = TerminalResource::decode(json!({"id": "terminal_codex_main"})).unwrap();
        inv.apply_snapshot(vec![shell, tui.clone()]);
        assert_eq!(inv.harness_terminal(&tf, false), H::Ready { terminal: tui });

        assert!(can_type(None) && can_type(Some(4)) && !can_type(Some(3)) && !can_type(Some(1)));
        let ro = AttachOptions {
            read_only: true,
            slice_key: Some("host_1".into()),
        };
        assert_eq!(attach_options(Some(2), Some("host_1")), ro);
        assert_eq!(attach_options(None, Some("")), AttachOptions::default());
    }
}
