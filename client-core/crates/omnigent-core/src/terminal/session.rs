//! The session's own (harness) terminal: discovery and attach permissions.

use std::collections::BTreeMap;

use super::{inventory::TerminalInventory, resource::TerminalResource, rest::AttachOptions};
use crate::macros::{build, lut, methods, pub_consts, pub_enums};

pub_consts! {
    pub const TERMINAL_UI_LABEL: &str = "omnigent.ui" => "The session label that marks a terminal-first session.";
    pub const TERMINAL_UI_VALUE: &str = "terminal" => "Its value.";
    pub const OWNER_LEVEL: i64 = 4 => "The permission level that may type into a shared PTY (`LEVEL_OWNER` in `omnigent/server/auth.py`).";
}
pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum HarnessTerminal { NotTerminalFirst, StartingUp, Unavailable, Ready { terminal: TerminalResource } }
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

methods! {
    #[must_use] pub fn is_terminal_first(labels: &BTreeMap<String, String>) -> bool => "Whether a session with `labels` shows its harness TUI (a Chat/Terminal switcher)." { labels.get(TERMINAL_UI_LABEL).map(String::as_str) == Some(TERMINAL_UI_VALUE) }
    #[must_use] pub fn attach_options(permission_level: Option<i64>, host_id: Option<&str>) -> AttachOptions => "The attach options for a caller with `permission_level` on a session hosted by `host_id`." {
        build! { AttachOptions { read_only: !can_type(permission_level), slice_key: host_id.filter(|id| !id.is_empty()).map(str::to_owned) } }
    }
}

impl TerminalInventory {
    methods! {
        #[must_use] pub fn agent_terminal(&self) -> Option<&TerminalResource> => "The session's agent terminal, if listed." { self.terminals().iter().find(|t| t.is_agent_terminal()) }
        #[must_use] pub fn harness_terminal(&self, labels: &BTreeMap<String, String>, terminal_pending: bool) -> HarnessTerminal => "What a session with `labels` and the runner's `terminal_pending` flag can show in its Terminal view." {
            if !is_terminal_first(labels) { return HarnessTerminal::NotTerminalFirst; }
            lut! { self.agent_terminal(); Some(t) => HarnessTerminal::Ready { terminal: t.clone() }; None if terminal_pending => HarnessTerminal::StartingUp; None => HarnessTerminal::Unavailable; }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, eqs};
    use serde_json::json;

    #[test]
    fn harness_terminal_discovery_and_typing_permissions() {
        use HarnessTerminal as H;
        let labels = |v: Option<&str>| {
            v.map(|s| BTreeMap::from([(TERMINAL_UI_LABEL.to_owned(), s.to_owned())]))
                .unwrap_or_default()
        };
        let (mut inv, tf) = (TerminalInventory::new("conv_1"), labels(Some("terminal")));
        eqs! {
            inv.harness_terminal(&labels(None), true) => H::NotTerminalFirst; inv.harness_terminal(&labels(Some("chat")), true) => H::NotTerminalFirst;
            inv.harness_terminal(&tf, true) => H::StartingUp; inv.harness_terminal(&tf, false) => H::Unavailable;
        }
        let (shell, tui) = (
            TerminalResource::decode(json!({"id": "terminal_zsh_u-1"})).unwrap(),
            TerminalResource::decode(json!({"id": "terminal_codex_main"})).unwrap(),
        );
        inv.apply_snapshot(vec![shell, tui.clone()]);
        asserts! { can_type(None); can_type(Some(4)); !can_type(Some(3)); !can_type(Some(1)); }
        eqs! {
            inv.harness_terminal(&tf, false) => H::Ready { terminal: tui };
            attach_options(Some(2), Some("host_1")) => AttachOptions { read_only: true, slice_key: Some("host_1".into()) };
            attach_options(None, Some("")) => AttachOptions::default();
        }
    }
}
