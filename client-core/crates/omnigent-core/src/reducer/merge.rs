//! In-place reconciliation of the live reducer with an authoritative snapshot.

use std::collections::{BTreeMap, BTreeSet, HashSet};

use super::activity::{drop_handback_results, handback_calls, is_result_of};
use super::live::{LiveReducer, matches_text, same_tool_call};
use super::ops::{ChangeSet, RowOp, diff_rows, index_of};
use super::state::{ConversationSnapshot, LIVE_PREFIX, Row, TurnStatus};
use crate::macros::methods;

impl LiveReducer {
    methods! {
        pub fn prepend_history(&mut self, rows: Vec<Row>) -> ChangeSet => "Puts older history `rows` (chronological) above the transcript." {
            let checkpoint = self.checkpoint();
            let shown: HashSet<&str> = self.snap.rows.iter().map(|r| r.id.as_str()).collect();
            let mut older: Vec<Row> = rows.into_iter().filter(|r| !shown.contains(r.id.as_str())).collect();
            let mut changes = self.finish(&checkpoint);
            if older.is_empty() { return changes; }
            // A handback on either side can hide a result across the boundary.
            let handbacks = handback_calls(older.iter().chain(&self.snap.rows));
            if !handbacks.is_empty() {
                older.retain(|r| !is_result_of(r, &handbacks));
                self.snap.rows.retain(|r| {
                    let hidden = is_result_of(r, &handbacks);
                    if hidden { changes.rows.push(RowOp::Remove { id: r.id.clone() }); }
                    !hidden
                });
            }
            changes.rows.extend(older.iter().enumerate().map(|(at, r)| RowOp::Insert { index: index_of(at), row: r.clone() }));
            self.snap.rows.splice(0..0, older);
            changes
        }
        pub fn reconcile(&mut self, authoritative: ConversationSnapshot) -> ChangeSet => "Replaces committed state with `authoritative` (a hydration or reconnect read) while keeping live previews that history does not contain yet." {
            let checkpoint = self.checkpoint();
            let (previous_rows, previous_status) = (std::mem::take(&mut self.snap.rows), self.snap.header.status);
            let prev_committed: HashSet<&str> = previous_rows.iter().filter(|r| !r.id.starts_with(LIVE_PREFIX)).map(|r| r.id.as_str()).collect();
            let mut previews: Vec<Row> = previous_rows.iter().filter(|r| r.is_ephemeral()).cloned().collect();
            let (mut anchors, mut stale_text) = (BTreeMap::new(), BTreeSet::new());
            for msg in authoritative.rows.iter().filter(|r| r.startup_delivery.is_none()) {
                let Some((at, preview)) = previews.iter().enumerate().find(|(_, p)| p.id == msg.id || self.matches_activity(p, msg) || (!prev_committed.contains(msg.id.as_str()) && matches_text(p, msg))) else { continue; };
                // A history read can finish with an older prefix while the stream already advanced.
                if preview.is_streaming && preview.activity.is_none() && preview.text.chars().count() > msg.text.chars().count() && preview.text.starts_with(&msg.text) {
                    stale_text.insert(msg.id.clone());
                    continue;
                }
                let preview = previews.remove(at);
                anchors.insert(preview.id.clone(), msg.id.clone());
                self.retire_preview(&preview);
            }
            anchor_renamed_commits(&previous_rows, &authoritative.rows, &mut anchors);
            let mut event_state = self.snap.event_state.clone();
            event_state.merge(&authoritative.event_state);
            self.server_status = authoritative.header.status;
            self.snap = authoritative;
            self.snap.rows.retain(|r| !stale_text.contains(&r.id));
            self.snap.event_state = event_state;
            self.state_dirty = true;
            self.snap.decisions.retain(|d| !self.resolved_decisions.contains(&d.id));
            if !self.snap.has_pending_decisions() && self.snap.header.status == TurnStatus::NeedsResponse && previous_status != TurnStatus::NeedsResponse {
                self.snap.header.status = previous_status;
            }
            let streaming = previews.iter().any(|p| p.is_streaming);
            self.reinsert_previews(&previous_rows, previews, &anchors);
            drop_handback_results(&mut self.snap.rows);
            if streaming && !self.snap.has_pending_decisions() { self.snap.header.status = TurnStatus::Running; }
            let mut changes = self.finish(&checkpoint);
            changes.rows = diff_rows(&previous_rows, &self.snap.rows);
            changes
        }
        pub(super) fn reinsert_previews(&mut self, previous_rows: &[Row], previews: Vec<Row>, anchors: &BTreeMap<String, String>) {
            let committed: HashSet<String> = self.snap.rows.iter().map(|r| r.id.clone()).collect();
            let (mut inserted, empty) = (HashSet::new(), HashSet::new());
            for preview in previews {
                let Some(old) = previous_rows.iter().position(|r| r.id == preview.id) else { continue; };
                let anchor_of = |r: &Row, also: &HashSet<String>| anchors.get(&r.id).cloned().or_else(|| (committed.contains(&r.id) || also.contains(&r.id)).then(|| r.id.clone()));
                let pos = |a: String| self.snap.rows.iter().position(|r| r.id == a);
                let next = previous_rows.iter().skip(old + 1).find_map(|r| anchor_of(r, &empty)).and_then(pos);
                let at = next.unwrap_or_else(|| previous_rows.iter().take(old).rev().find_map(|r| anchor_of(r, &inserted)).and_then(pos).map_or(self.snap.rows.len(), |a| a + 1));
                inserted.insert(preview.id.clone());
                self.snap.rows.insert(at.min(self.snap.rows.len()), preview);
            }
        }
    }
}

methods! {
    fn anchor_renamed_commits(previous: &[Row], authoritative: &[Row], anchors: &mut BTreeMap<String, String>) {
        let present: HashSet<&str> = authoritative.iter().map(|r| r.id.as_str()).collect();
        let mut claimed: HashSet<String> = anchors.values().cloned().collect();
        for row in previous {
            if row.is_ephemeral() || present.contains(row.id.as_str()) { continue; }
            if let Some(renamed) = authoritative.iter().find(|c| !claimed.contains(c.id.as_str()) && same_tool_call(row, c)) {
                claimed.insert(renamed.id.clone());
                anchors.insert(row.id.clone(), renamed.id.clone());
            }
        }
    }
}
