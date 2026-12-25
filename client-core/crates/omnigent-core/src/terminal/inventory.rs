//! A session's terminal list, kept current from REST snapshots and stream events.

use std::collections::BTreeMap;

use omnigent_protocol::ServerStreamEvent;

use super::resource::TerminalResource;
use crate::macros::{pub_enums, pub_structs};

/// How long a terminal reads as active after an activity pulse, in ms.
pub const ACTIVITY_WINDOW_MS: u64 = 1_500;

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum TerminalStatus { Active, Idle, Exited, Unknown }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum InventoryError { #[error("terminal resource in session.resource.created is malformed: {message}")] MalformedResource { message: String } }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct TerminalRow { pub resource: TerminalResource, pub status: TerminalStatus }
    /// The terminals of one session. See the [module docs](self).
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct TerminalInventory { session_id: String, terminals: Vec<TerminalResource>, activity: BTreeMap<String, u64> }
}

impl TerminalInventory {
    /// An empty inventory for `session_id`.
    pub fn new(session_id: impl Into<String>) -> Self {
        Self {
            session_id: session_id.into(),
            terminals: Vec::new(),
            activity: BTreeMap::new(),
        }
    }

    /// The session.
    #[must_use]
    pub fn session_id(&self) -> &str {
        &self.session_id
    }

    /// The terminals, in creation order.
    #[must_use]
    pub fn terminals(&self) -> &[TerminalResource] {
        &self.terminals
    }

    /// The terminal with `id`.
    #[must_use]
    pub fn get(&self, id: &str) -> Option<&TerminalResource> {
        self.terminals.iter().find(|terminal| terminal.id == id)
    }

    /// Replaces the list with an authoritative snapshot, keeping activity pulses for terminals that are still present.
    pub fn apply_snapshot(&mut self, terminals: Vec<TerminalResource>) {
        self.terminals = Vec::with_capacity(terminals.len());
        for terminal in terminals {
            self.upsert(terminal);
        }
        let ids: Vec<String> = self.terminals.iter().map(|t| t.id.clone()).collect();
        self.activity.retain(|id, _| ids.contains(id));
    }

    /// Adds `terminal`, or replaces the row with the same id in place.
    pub fn upsert(&mut self, terminal: TerminalResource) {
        if let Some(existing) = self.terminals.iter_mut().find(|t| t.id == terminal.id) {
            *existing = terminal;
        } else {
            self.terminals.push(terminal);
        }
    }

    /// Removes the terminal with `id`. Returns whether it was present.
    pub fn remove(&mut self, id: &str) -> bool {
        self.activity.remove(id);
        let before = self.terminals.len();
        self.terminals.retain(|terminal| terminal.id != id);
        before != self.terminals.len()
    }

    /// Applies one stream event at `now_ms`.
    /// # Errors
    /// [`InventoryError::MalformedResource`] for a terminal creation whose resource cannot be decoded.
    pub fn apply_event(
        &mut self,
        event: &ServerStreamEvent,
        now_ms: u64,
    ) -> Result<bool, InventoryError> {
        match event {
            ServerStreamEvent::SessionResourceCreated(created) => {
                let is_terminal = created
                    .resource
                    .get("type")
                    .and_then(serde_json::Value::as_str)
                    == Some("terminal");
                if !is_terminal || created.session_id().is_some_and(|id| id != self.session_id) {
                    return Ok(false);
                }
                let terminal =
                    TerminalResource::decode(serde_json::Value::Object(created.resource.clone()))
                        .map_err(|message| InventoryError::MalformedResource { message })?;
                self.upsert(terminal);
                Ok(true)
            }
            ServerStreamEvent::SessionResourceDeleted(deleted) => {
                let other_type = deleted
                    .resource_type
                    .as_deref()
                    .is_some_and(|kind| kind != "terminal");
                let other_session = deleted
                    .session_id
                    .as_deref()
                    .is_some_and(|id| id != self.session_id);
                if other_type || other_session {
                    return Ok(false);
                }
                Ok(self.remove(&deleted.resource_id))
            }
            ServerStreamEvent::SessionTerminalActivity(activity) => {
                if activity.terminal_id.is_empty()
                    || activity
                        .session_id
                        .as_deref()
                        .is_some_and(|id| id != self.session_id)
                {
                    return Ok(false);
                }
                self.activity.insert(activity.terminal_id.clone(), now_ms);
                Ok(true)
            }
            _ => Ok(false),
        }
    }

    /// The badge for `terminal` at `now_ms`.
    #[must_use]
    pub fn status(&self, terminal: &TerminalResource, now_ms: u64) -> TerminalStatus {
        match terminal.running {
            Some(false) => TerminalStatus::Exited,
            running => {
                let active = self
                    .activity
                    .get(&terminal.id)
                    .is_some_and(|at| now_ms.saturating_sub(*at) < ACTIVITY_WINDOW_MS);
                match (active, running) {
                    (true, _) => TerminalStatus::Active,
                    (false, Some(true)) => TerminalStatus::Idle,
                    (false, _) => TerminalStatus::Unknown,
                }
            }
        }
    }

    /// Every terminal with its badge at `now_ms`.
    #[must_use]
    pub fn rows(&self, now_ms: u64) -> Vec<TerminalRow> {
        self.terminals
            .iter()
            .map(|resource| TerminalRow {
                resource: resource.clone(),
                status: self.status(resource, now_ms),
            })
            .collect()
    }

    /// The user's shells: every terminal except the agent's own.
    #[must_use]
    pub fn user_shells(&self, now_ms: u64) -> Vec<TerminalRow> {
        self.rows(now_ms)
            .into_iter()
            .filter(|row| !row.resource.is_agent_terminal())
            .collect()
    }

    /// When the earliest active badge lapses, as an absolute `now_ms`, if any is active.
    #[must_use]
    pub fn next_activity_expiry(&self, now_ms: u64) -> Option<u64> {
        self.activity
            .values()
            .map(|at| at.saturating_add(ACTIVITY_WINDOW_MS))
            .filter(|expiry| *expiry > now_ms)
            .min()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{eqs, for_cases};
    use serde_json::json;
    fn terminal(id: &str, running: Option<bool>) -> TerminalResource {
        let mut meta = serde_json::Map::new();
        if let Some(r) = running {
            meta.insert("running".into(), json!(r));
        }
        TerminalResource::decode(
            json!({"id": id, "type": "terminal", "session_id": "conv_1", "metadata": meta}),
        )
        .unwrap()
    }
    fn ev(raw: &str) -> ServerStreamEvent {
        serde_json::from_str(raw).unwrap()
    }

    #[test]
    fn events_pulses_filtering_and_snapshot_badges() {
        let mut inv = TerminalInventory::new("conv_1");
        inv.apply_snapshot(vec![terminal("terminal_claude_main", Some(true))]);
        let created = ev(
            r#"{"type":"session.resource.created","resource":{"id":"terminal_zsh_u-1","type":"terminal","session_id":"conv_1","name":"zsh:u-1","metadata":{"running":true}}}"#,
        );
        let pulse = ev(
            r#"{"type":"session.terminal.activity","session_id":"conv_1","terminal_id":"terminal_zsh_u-1"}"#,
        );
        let del = ev(
            r#"{"type":"session.resource.deleted","resource_id":"terminal_zsh_u-1","resource_type":"terminal","session_id":"conv_1"}"#,
        );
        eqs! {
            TerminalInventory::new("conv_a").session_id() => "conv_a";
            inv.apply_event(&created, 0) => Ok(true); inv.apply_event(&created, 0) => Ok(true);
            (inv.terminals().len(), inv.user_shells(0).len()) => (2, 1);
            inv.apply_event(&pulse, 10_000) => Ok(true);
        }
        let shell = inv.get("terminal_zsh_u-1").unwrap().clone();
        eqs! {
            (inv.status(&shell, 10_000), inv.next_activity_expiry(10_000)) => (TerminalStatus::Active, Some(11_500));
            (inv.status(&shell, 11_500), inv.next_activity_expiry(11_500)) => (TerminalStatus::Idle, None);
            inv.apply_event(&del, 0) => Ok(true); (inv.terminals().len(), inv.apply_event(&del, 0)) => (1, Ok(false));
        }
        let mut filt = TerminalInventory::new("conv_1");
        for_cases! { raw in {
            r#"{"type":"session.resource.created","resource":{"id":"f1","type":"file"}}"#;
            r#"{"type":"session.resource.created","resource":{"id":"t1","type":"terminal","session_id":"conv_2"}}"#;
            r#"{"type":"session.resource.deleted","resource_id":"t1","resource_type":"environment"}"#;
            r#"{"type":"session.terminal.activity","session_id":"conv_2","terminal_id":"t1"}"#;
            r#"{"type":"session.heartbeat"}"#;
        } { assert_eq!(filt.apply_event(&ev(raw), 0), Ok(false)); }}
        assert!(filt.terminals().is_empty() && filt.apply_event(&ev(r#"{"type":"session.resource.created","resource":{"id":"a/b","type":"terminal"}}"#), 0).is_err());
        filt.apply_snapshot(vec![
            terminal("t1", Some(false)),
            terminal("t2", None),
            terminal("t2", Some(true)),
        ]);
        let rows = filt.rows(0);
        filt.apply_event(
            &ev(r#"{"type":"session.terminal.activity","terminal_id":"t1"}"#),
            0,
        )
        .unwrap();
        eqs! { (rows.len(), rows[0].status, rows[1].status, filt.rows(0)[0].status) => (2, TerminalStatus::Exited, TerminalStatus::Idle, TerminalStatus::Exited); }
        filt.apply_snapshot(vec![terminal("t2", None)]);
        eqs! { (filt.rows(0)[0].status, filt.next_activity_expiry(0)) => (TerminalStatus::Unknown, None); }
    }
}
