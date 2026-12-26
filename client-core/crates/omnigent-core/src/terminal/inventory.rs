//! A session's terminal list, kept current from REST snapshots and stream events.

use std::collections::BTreeMap;

use omnigent_protocol::ServerStreamEvent;

use super::resource::TerminalResource;
use crate::macros::{build, lut, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    pub const ACTIVITY_WINDOW_MS: u64 = 1_500 => "How long a terminal reads as active after an activity pulse, in ms.";
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum TerminalStatus { Active, Idle, Exited, Unknown }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum InventoryError { #[error("terminal resource in session.resource.created is malformed: {message}")] MalformedResource { message: String } }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct TerminalRow {
        #[cfg_attr(feature = "uniffi", uniffi(name = "terminal"))] pub resource: TerminalResource,
        pub status: TerminalStatus,
    }
    /// The terminals of one session.
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct TerminalInventory { session_id: String, terminals: Vec<TerminalResource>, activity: BTreeMap<String, u64> }
}

impl TerminalInventory {
    methods! {
        pub fn new(session_id: impl Into<String>) -> Self => "Empty inventory for `session_id`." {
            build! { Self { session_id: session_id.into(), terminals: Vec::new(), activity: BTreeMap::new() } }
        }
        #[must_use] pub fn session_id(&self) -> &str => "The session." { &self.session_id }
        #[must_use] pub fn terminals(&self) -> &[TerminalResource] => "Terminals in creation order." { &self.terminals }
        #[must_use] pub fn get(&self, id: &str) -> Option<&TerminalResource> => "Terminal with `id`." { self.terminals.iter().find(|t| t.id == id) }
        pub fn apply_snapshot(&mut self, terminals: Vec<TerminalResource>) => "Replaces list with snapshot, preserving active pulses for remaining terminals." {
            self.terminals = Vec::with_capacity(terminals.len());
            for t in terminals { self.upsert(t); }
            let ids: Vec<String> = self.terminals.iter().map(|t| t.id.clone()).collect();
            self.activity.retain(|id, _| ids.contains(id));
        }
        pub fn upsert(&mut self, terminal: TerminalResource) => "Adds or replaces terminal in place." {
            lut! { self.terminals.iter_mut().find(|t| t.id == terminal.id); Some(e) => *e = terminal; None => self.terminals.push(terminal); }
        }
        pub fn remove(&mut self, id: &str) -> bool => "Removes terminal `id`; returns whether present." {
            self.activity.remove(id);
            let before = self.terminals.len();
            self.terminals.retain(|t| t.id != id);
            before != self.terminals.len()
        }
        /// Applies one stream event at `now_ms`.
        /// # Errors
        /// [`InventoryError::MalformedResource`] for an undecodable terminal resource.
        pub fn apply_event(&mut self, event: &ServerStreamEvent, now_ms: u64) -> Result<bool, InventoryError> {
            let wrong_session = |sid: Option<&str>| sid.is_some_and(|id| id != self.session_id);
            lut! { event;
                ServerStreamEvent::SessionResourceCreated(c) => {
                    if c.resource.get("type").and_then(serde_json::Value::as_str) != Some("terminal") || wrong_session(c.session_id()) { return Ok(false); }
                    let terminal = TerminalResource::decode(serde_json::Value::Object(c.resource.clone())).map_err(|message| InventoryError::MalformedResource { message })?;
                    self.upsert(terminal);
                    Ok(true)
                };
                ServerStreamEvent::SessionResourceDeleted(d) => {
                    if d.resource_type.as_deref().is_some_and(|k| k != "terminal") || wrong_session(d.session_id.as_deref()) { return Ok(false); }
                    Ok(self.remove(&d.resource_id))
                };
                ServerStreamEvent::SessionTerminalActivity(a) => {
                    if a.terminal_id.is_empty() || wrong_session(a.session_id.as_deref()) { return Ok(false); }
                    self.activity.insert(a.terminal_id.clone(), now_ms);
                    Ok(true)
                };
                _ => Ok(false);
            }
        }
        #[must_use] pub fn status(&self, terminal: &TerminalResource, now_ms: u64) -> TerminalStatus => "Badge for `terminal` at `now_ms`." {
            let active = self.activity.get(&terminal.id).is_some_and(|at| now_ms.saturating_sub(*at) < ACTIVITY_WINDOW_MS);
            lut! { (terminal.running, active);
                (Some(false), _) => TerminalStatus::Exited; (_, true) => TerminalStatus::Active;
                (Some(true), false) => TerminalStatus::Idle; (None, false) => TerminalStatus::Unknown;
            }
        }
        #[must_use] pub fn rows(&self, now_ms: u64) -> Vec<TerminalRow> => "Every terminal with its badge." {
            self.terminals.iter().map(|r| build! { TerminalRow { resource: r.clone(), status: self.status(r, now_ms) } }).collect()
        }
        #[must_use] pub fn user_shells(&self, now_ms: u64) -> Vec<TerminalRow> => "User shells excluding the agent terminal." {
            self.rows(now_ms).into_iter().filter(|r| !r.resource.is_agent_terminal()).collect()
        }
        #[must_use] pub fn next_activity_expiry(&self, now_ms: u64) -> Option<u64> => "Earliest active badge lapse timestamp." {
            self.activity.values().map(|at| at.saturating_add(ACTIVITY_WINDOW_MS)).filter(|e| *e > now_ms).min()
        }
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
            (inv.apply_event(&created, 0), inv.apply_event(&created, 0)) => (Ok(true), Ok(true));
            (inv.terminals().len(), inv.user_shells(0).len(), inv.apply_event(&pulse, 10_000)) => (2, 1, Ok(true));
        }
        let shell = inv.get("terminal_zsh_u-1").unwrap().clone();
        eqs! {
            (inv.status(&shell, 10_000), inv.next_activity_expiry(10_000)) => (TerminalStatus::Active, Some(11_500));
            (inv.status(&shell, 11_500), inv.next_activity_expiry(11_500)) => (TerminalStatus::Idle, None);
            (inv.apply_event(&del, 0), inv.terminals().len(), inv.apply_event(&del, 0)) => (Ok(true), 1, Ok(false));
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
