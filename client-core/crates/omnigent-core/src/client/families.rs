use std::collections::{BTreeMap, BTreeSet};

use futures::future::join_all;
use serde_json::json;

use super::requests::{
    acknowledgement, invalid_input, session_path, uncertain_ack, validate_identifier,
};
use super::sessions::{SessionChange, SessionSummary, decode_snapshot_value};
use super::{ClientEvent, SessionError, State, lock};
use crate::session_families::NESTED_MEMBER_EDIT_REFUSAL;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum BatchRoute {
    Send,
    CarriedBy(usize),
    Refused,
}
fns! {
    pub(super) fn nested_member_refusal() -> SessionError => invalid_input(NESTED_MEMBER_EDIT_REFUSAL);
    pub(super) fn family_changed_by(change: &SessionChange, row: Option<&SessionSummary>) -> Option<String> => {
        let row = row?;
        let family = row.family.as_ref()?;
        let represents = family.representative_id.as_deref() == Some(row.id.as_str());
        match change {
            SessionChange::Pinned { .. } | SessionChange::PinnedAt(_) | SessionChange::Project(_) => represents.then(|| family.id.clone()),
            SessionChange::Archived { .. } => Some(family.id.clone()),
            SessionChange::Title(_) | SessionChange::Muted(_) => None,
        }
    };
    pub(super) fn batch_routes(edits: &[(String, SessionChange)], cached: impl Fn(&str) -> Option<SessionSummary>) -> Vec<BatchRoute> => {
        let moves = |i: usize| matches!(edits.get(i), Some((_, SessionChange::Project(_))));
        let routes: Vec<BatchRoute> = edits.iter().enumerate().map(|(i, (id, _))| {
            let Some(rep) = cached(id).filter(|r| moves(i) && r.is_nested_member()).and_then(|r| r.family.and_then(|f| f.representative_id)) else {
                return BatchRoute::Send;
            };
            edits.iter().enumerate().position(|(o, (oid, _))| *oid == rep && moves(o)).map_or(BatchRoute::Refused, BatchRoute::CarriedBy)
        }).collect();
        if !routes.contains(&BatchRoute::Refused) { return routes; }
        (0..edits.len()).map(|i| if moves(i) { BatchRoute::Refused } else { BatchRoute::Send }).collect()
    };
}
impl_fns! {
    State {
        pub(super) fn family_members(&self, family_id: &str, except: &str) -> Vec<String> =>
            self.summaries.values().filter(|r| r.id != except && r.family.as_ref().is_some_and(|f| f.id == family_id))
                .map(|r| r.id.clone()).collect();
    }
}
client_methods! {
    pub(super) async fn refresh_family(&self, family_id: &str, except: &str) -> raw BTreeMap<String, SessionSummary> => {
        let members = lock(&self.state).family_members(family_id, except);
        let reads = join_all(members.iter().map(|id| self.fetch_snapshot(id))).await;
        let mut state = lock(&self.state);
        let (mut refreshed, mut unread) = (BTreeMap::new(), false);
        for (member, read) in members.into_iter().zip(reads) {
            match read.and_then(|(d, e)| state.accept_projection(&d.projection, e)) {
                Ok(summary) => { state.settle_intents(&summary); refreshed.insert(member, summary); }
                Err(SessionError::SessionNotFound { .. }) => state.forget_session(&member),
                Err(_) => unread = true,
            }
        }
        if !refreshed.is_empty() { state.events.push(ClientEvent::SessionsChanged { sessions: refreshed.values().cloned().collect() }); }
        if unread { state.events.push(ClientEvent::InventoryInvalidated); }
        refreshed
    };
    pub dispatched move_to_nest(&self, session_id: &str, destination_id: Option<&str>) -> SessionSummary => {
        let path = session_path(session_id, "")?;
        if let Some(d) = destination_id { validate_identifier(d)?; }
        let (left, epoch) = {
            let state = lock(&self.state);
            let cached = state.summaries.get(session_id);
            if cached.is_some_and(|r| !r.can_archive()) { return Err(SessionError::ReadOnly); }
            (cached.and_then(|r| r.family.as_ref().map(|f| f.id.clone())), state.metadata_epoch(session_id))
        };
        let response = self.write(self.prepare("PATCH", &path, &[], Some(&json!({ "nest_source_id": destination_id })))?).await?;
        let decoded = decode_snapshot_value(acknowledgement(&path, &response)?).map_err(uncertain_ack(&path))?;
        let moved = {
            let mut state = lock(&self.state);
            let moved = state.accept_projection(&decoded.projection, epoch)?;
            state.settle_intents(&moved);
            state.events.push(ClientEvent::SessionsChanged { sessions: vec![moved.clone()] });
            moved
        };
        let joined = moved.family.as_ref().map(|f| f.id.clone());
        let mut families = BTreeSet::new();
        families.extend([left, joined].into_iter().flatten());
        for family in families {
            self.refresh_family(&family, session_id).await;
        }
        Ok(moved)
    };
}

#[cfg(test)]
#[path = "families_edit_tests.rs"]
mod edit_tests;
#[cfg(test)]
#[path = "families_tests.rs"]
mod tests;
