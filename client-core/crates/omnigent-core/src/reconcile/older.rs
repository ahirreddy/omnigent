//! Older history above the newest page, retained across rehydrations while pages overlap; side chats omit parent-inherited items.

use std::collections::{BTreeSet, HashSet};

use omnigent_protocol::{ConversationItem, ItemData, MessageRole};

use super::{
    ConversationSync, Link, SyncError, SyncUpdate, answered_cards, header_from_snapshot,
    history_snapshot, project_history_rows,
};
use crate::macros::{build, choose, methods, pub_structs};
use crate::message_cache::{MAX_SAVED_ITEMS, SavedConversation};
use crate::reducer::{ProjectionError, Row};

pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Default)] pub struct HistoryPaging { pub has_older: bool, pub is_loading: bool }
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct HistoryItems { pub older: Vec<ConversationItem>, pub newest: Vec<ConversationItem>, pub cursor: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct OlderHistoryRequest { pub session_id: String, pub cursor: String, generation: u64, ticket: u64 }
    #[derive(Debug, Clone, Default)] pub(super) struct OlderHistory {
        pub(super) failed_inputs: Vec<omnigent_protocol::sessions::FailedInput>, items: Vec<ConversationItem>,
        newest: Vec<ConversationItem>, cursor: Option<String>, loading: Option<u64>, next_ticket: u64, pub(super) inherited_before: Option<i64>,
    }
}

/// `items` (oldest first) without those before `inherited_before`, dropping `cursor` once copied history is reached.
pub(super) fn own_items<'a>(
    items: &[ConversationItem],
    cursor: Option<&'a str>,
    inherited_before: Option<i64>,
) -> (Vec<ConversationItem>, Option<&'a str>) {
    let Some(start) = inherited_before else {
        return (items.to_vec(), cursor);
    };
    let own: Vec<ConversationItem> = items
        .iter()
        .filter(|i| i.created_at.is_none_or(|c| c >= start))
        .cloned()
        .collect();
    let reached = own.len() < items.len();
    (own, choose! { reached => None; cursor })
}

impl OlderHistory {
    methods! {
        fn prepend_rows(&self, page: &[ConversationItem], shown: &HashSet<&str>, retained_has_revisions: bool) -> Result<Vec<Row>, ProjectionError> {
            let outputs = answered_cards::tool_outputs(page.iter().chain(&self.items).chain(&self.newest));
            let (mut revisit, mut before_interrupt) = (HashSet::new(), false);
            for item in self.items.iter().rev() {
                if item.is_interrupt_marker() {
                    if retained_has_revisions { return project_history_rows(page.iter().chain(&self.items), &outputs); }
                    before_interrupt = true;
                }
                if before_interrupt || matches!(item.data, ItemData::FunctionCall(_)) { revisit.insert(item.id.as_str()); }
                if matches!(&item.data, ItemData::Message(m) if m.role == MessageRole::Assistant && !m.is_meta) { before_interrupt = false; }
            }
            let needed = self.items.iter().filter(|i| !shown.contains(i.id.as_str()) || revisit.contains(i.id.as_str()));
            project_history_rows(page.iter().chain(needed), &outputs)
        }
        pub(super) fn compose_snapshot(&mut self, session: &omnigent_protocol::SessionSnapshot, items: &[ConversationItem], older_cursor: Option<&str>) -> Vec<ConversationItem> {
            self.inherited_before = crate::session_tools::side_chat_inherited_before(session.labels.value(), session.harness.value().map(String::as_str), session.created_at);
            self.failed_inputs.clone_from(&session.failed_inputs);
            let (own, cursor) = own_items(items, older_cursor, self.inherited_before);
            self.compose(&own, cursor)
        }
        pub(super) fn settle_startup(&mut self, event: &omnigent_protocol::ServerStreamEvent) {
            let omnigent_protocol::ServerStreamEvent::SessionInputConsumed(consumed) = event else { return; };
            let Some(id) = &consumed.data.cleared_pending_id else { return; };
            let count = self.failed_inputs.len();
            self.failed_inputs.retain(|i| i.input.pending_id != *id);
            if self.failed_inputs.len() != count && let Ok(item) = consumed.data.item() && !self.newest.iter().any(|k| k.id == item.id) {
                self.newest.push(item);
            }
        }
        pub(super) fn compose(&mut self, page: &[ConversationItem], older_cursor: Option<&str>) -> Vec<ConversationItem> {
            let in_page: BTreeSet<&str> = page.iter().map(|i| i.id.as_str()).collect();
            let reached = older_cursor.and_then(|_| self.items.iter().chain(&self.newest).position(|i| in_page.contains(i.id.as_str())));
            let above: Vec<ConversationItem> = self.items.iter().chain(&self.newest).take(reached.unwrap_or(0)).cloned().collect();
            if above.is_empty() && self.cursor.as_deref() != older_cursor { (self.cursor, self.loading) = (older_cursor.map(str::to_owned), None); }
            (self.newest, self.items) = (page.to_vec(), above);
            self.items.iter().chain(page).cloned().collect()
        }
        fn items(&self, limit: usize) -> HistoryItems {
            let newest_start = self.newest.len().saturating_sub(limit);
            let older_start = self.items.len().saturating_sub(limit.saturating_sub(self.newest.len()));
            let (older, newest) = (self.items.get(older_start..).unwrap_or_default(), self.newest.get(newest_start..).unwrap_or_default());
            let cursor = choose! { older_start > 0 || newest_start > 0 => older.first().or_else(|| newest.first()).map(|i| i.id.clone()); self.cursor.clone() };
            build! { HistoryItems { older: older.to_vec(), newest: newest.to_vec(), cursor } }
        }
        fn restore(&mut self, history: HistoryItems, inherited_before: Option<i64>, failed_inputs: Vec<omnigent_protocol::sessions::FailedInput>) {
            *self = build! { Self { failed_inputs, items: history.older, newest: history.newest, cursor: history.cursor, loading: None, next_ticket: self.next_ticket, inherited_before } };
        }
        pub(super) fn clear(&mut self) { *self = build! { Self { next_ticket: self.next_ticket, ..Self::default() } }; }
        pub(super) const fn paging(&self) -> HistoryPaging { build! { HistoryPaging { has_older: self.cursor.is_some(), is_loading: self.loading.is_some() } } }
    }
}

impl ConversationSync {
    methods! {
        #[must_use] pub const fn history_paging(&self) -> HistoryPaging => "Whether older history exists and whether it is loading." { self.older.paging() }
        #[must_use] pub fn history_items(&self) -> HistoryItems => "All held history and its cursor." { self.older.items(usize::MAX) }
        #[must_use] pub fn history_for_cache(&self) -> HistoryItems => "Contiguous suffix fitting in device cache." { self.older.items(MAX_SAVED_ITEMS) }
        /// Shows the device's saved copy before first hydration.
        /// # Errors
        /// The saved copy cannot be shown; nothing changes.
        pub fn restore_saved(&mut self, saved: &SavedConversation) -> Result<SyncUpdate, SyncError> {
            if self.link == Link::Stopped || self.published().is_some() || saved.session.id != self.session_id { return Ok(SyncUpdate::default()); }
            let mut session = saved.session.clone();
            if session.status.is_busy() { session.status = omnigent_protocol::SessionStatus::Idle; }
            let header = header_from_snapshot(&session, None)?;
            let items: Vec<ConversationItem> = saved.items().cloned().collect();
            let snapshot = history_snapshot(&session, &items, header)?;
            let inherited = crate::session_tools::side_chat_inherited_before(session.labels.value(), session.harness.value().map(String::as_str), session.created_at);
            self.older.restore(build! { HistoryItems { older: saved.older.clone(), newest: saved.newest.clone(), cursor: saved.older_cursor.clone() } }, inherited, session.failed_inputs);
            Ok(self.adopt(snapshot))
        }
        #[must_use] pub fn saved_conversation(&self, now: u64, mut session: omnigent_protocol::SessionSnapshot, streamed: &[ConversationItem]) -> SavedConversation => "Saves startup delivery evidence alongside history and streamed items." {
            session.failed_inputs.clone_from(&self.older.failed_inputs);
            SavedConversation::new(now, session, self.history_for_cache(), streamed)
        }
        #[must_use] pub fn next_older_history(&self) -> Option<OlderHistoryRequest> => "Next older page request without marking loading." {
            if self.link == Link::Stopped || self.older.loading.is_some() { return None; }
            Some(build! { OlderHistoryRequest { session_id: self.session_id.clone(), cursor: self.older.cursor.clone()?, generation: self.generation, ticket: self.older.next_ticket + 1 } })
        }
        pub fn begin_older_history(&mut self) -> Option<OlderHistoryRequest> => "Claims the next older page." {
            let req = self.next_older_history()?;
            (self.older.next_ticket, self.older.loading) = (req.ticket, Some(req.ticket));
            Some(req)
        }
        fn is_current_older(&self, request: &OlderHistoryRequest) -> bool {
            self.link != Link::Stopped && request.generation == self.generation && request.session_id == self.session_id
                && self.older.loading == Some(request.ticket) && self.older.cursor.as_deref() == Some(request.cursor.as_str())
        }
        pub fn older_history_failed(&mut self, request: &OlderHistoryRequest) -> bool => "Marks an older page read failed; returns whether current." {
            if !self.is_current_older(request) { return false; }
            self.older.loading = None;
            true
        }
        /// Prepends the loaded older page above the transcript; stale requests change nothing.
        /// # Errors
        /// An item cannot be shown.
        pub fn finish_older_history(&mut self, request: &OlderHistoryRequest, items: &[ConversationItem], next_cursor: Option<&str>) -> Result<SyncUpdate, SyncError> {
            if !self.is_current_older(request) { return Ok(SyncUpdate::default()); }
            self.older.loading = None;
            let (mut page, next_cursor) = own_items(items, next_cursor, self.older.inherited_before);
            let known: HashSet<&str> = self.older.items.iter().map(|i| i.id.as_str()).collect();
            page.retain(|i| !known.contains(i.id.as_str()));
            let shown: HashSet<&str> = self.published().into_iter().flat_map(|s| s.rows.iter().map(|r| r.id.as_str())).collect();
            let rows = self.older.prepend_rows(&page, &shown, known.len() != self.older.items.len())?;
            self.older.items.splice(0..0, page);
            self.older.cursor = next_cursor.map(str::to_owned);
            let changes = self.reducer.as_mut().map(|r| {
                let mut c = r.prepend_history(rows);
                c.rows.extend(r.reposition_failed_inputs(&self.older.failed_inputs, self.older.items.iter().chain(&self.older.newest)));
                c
            }).unwrap_or_default();
            Ok(self.publish(changes))
        }
    }
}
