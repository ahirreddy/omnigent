//! Which sessions to notify about, and when.

use std::collections::{BTreeMap, BTreeSet};

use omnigent_protocol::{Field, SessionListItem, SessionStatus};

use super::route::NotificationKind;
use crate::macros::{build, lut, methods, pub_consts, pub_structs};

pub_consts! {
    pub const IDLE_SETTLE_MS: u64 = 10_000 => "How long a session must stay idle after a turn ends before notifying.";
    pub const IDLE_BODY: &str = "Agent finished and is ready for your input." => "Default body for a finished turn.";
    pub const ELICITATION_BODY: &str = "Agent is asking for your input." => "Body for a new elicitation.";
}

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct ViewContext { pub active_session_id: Option<String>, pub window_focused: bool }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct AttentionNotification { pub session_id: String, pub kind: NotificationKind, pub title: Option<String>, pub body: String }
    #[derive(Debug, Clone, PartialEq, Eq)] struct DeferredTurnEnd { due_ms: u64, notification: AttentionNotification }
    /// Turn-end and elicitation transitions across session-list snapshots.
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct AttentionTracker {
        statuses: BTreeMap<String, SessionStatus>, turns_started: BTreeMap<String, u64>,
        elicitations: BTreeMap<String, u64>, deferred: BTreeMap<String, DeferredTurnEnd>,
        notified: BTreeSet<String>, runner_offline: BTreeSet<String>,
    }
}

impl ViewContext {
    methods! {
        #[must_use] pub fn is_viewing(&self, session_id: &str) -> bool => "Window focused and `session_id` open." {
            self.window_focused && self.active_session_id.as_deref() == Some(session_id)
        }
    }
}

impl AttentionNotification {
    methods! {
        #[must_use] pub const fn default_body(&self) -> &'static str => "Default notification body." {
            lut! { self.kind; NotificationKind::Approval => ELICITATION_BODY; NotificationKind::Completed | NotificationKind::Failed => IDLE_BODY; }
        }
    }
}

impl AttentionTracker {
    methods! {
        #[must_use] pub fn new() -> Self => "Tracker with no history." { Self::default() }
        pub fn observe(&mut self, rows: &[SessionListItem], view: &ViewContext, now_ms: u64, can_notify: bool) -> Vec<AttentionNotification> => "Applies a full session-list snapshot at `now_ms`." {
            let turn_ends: Vec<_> = rows.iter()
                .filter(|r| !is_archived(r) && (self.was_running(r) || self.started_turn(r)))
                .filter_map(|r| lut! { r.status; SessionStatus::Idle => Some(notification(r, NotificationKind::Completed)); SessionStatus::Failed => Some(notification(r, NotificationKind::Failed)); _ => None; })
                .collect();
            let mut asks: Vec<_> = rows.iter()
                .filter(|r| !is_archived(r) && self.elicitations.get(&r.id).is_some_and(|p| elicitation_count(r) > *p))
                .map(|r| notification(r, NotificationKind::Approval)).collect();
            self.record(rows, view);
            if !can_notify { return Vec::new(); }
            for turn_end in turn_ends {
                let id = &turn_end.session_id;
                if view.is_viewing(id) || self.runner_offline.contains(id) || self.notified.contains(id) { continue; }
                self.deferred.insert(id.clone(), build! { DeferredTurnEnd { due_ms: now_ms.saturating_add(IDLE_SETTLE_MS), notification: turn_end } });
            }
            asks.retain(|a| !view.is_viewing(&a.session_id) && !self.runner_offline.contains(&a.session_id));
            for ask in &asks { self.deferred.remove(&ask.session_id); }
            asks
        }
        fn was_running(&self, row: &SessionListItem) -> bool { self.statuses.get(&row.id) == Some(&SessionStatus::Running) }
        fn started_turn(&self, row: &SessionListItem) -> bool {
            matches!((self.turns_started.get(&row.id), row.turns_started.value()), (Some(prior), Some(count)) if count > prior)
        }
        fn record(&mut self, rows: &[SessionListItem], view: &ViewContext) {
            self.statuses = rows.iter().map(|r| (r.id.clone(), r.status.clone())).collect();
            self.turns_started = rows.iter().filter_map(|r| Some((r.id.clone(), *r.turns_started.value()?))).collect();
            self.elicitations = rows.iter().map(|r| (r.id.clone(), elicitation_count(r))).collect();
            self.runner_offline = rows.iter().filter(|r| matches!(r.runner_online, Field::Present(false))).map(|r| r.id.clone()).collect();
            let present: BTreeSet<&str> = rows.iter().map(|r| r.id.as_str()).collect();
            self.deferred.retain(|id, _| present.contains(id.as_str()));
            for r in rows.iter().filter(|r| r.status == SessionStatus::Running) { self.deferred.remove(&r.id); }
            self.notified.retain(|id| present.contains(id.as_str()) && !view.is_viewing(id));
        }
        #[must_use] pub fn next_deadline_ms(&self) -> Option<u64> => "Earliest deferred turn-end deadline." { self.deferred.values().map(|d| d.due_ms).min() }
        pub fn due(&mut self, view: &ViewContext, now_ms: u64) -> Vec<AttentionNotification> => "Turn ends whose settle window elapsed at `now_ms`." {
            let (due, waiting) = std::mem::take(&mut self.deferred).into_iter().partition(|(_, d)| d.due_ms <= now_ms);
            self.deferred = waiting;
            let mut fired = Vec::new();
            for (id, d) in due {
                if view.is_viewing(&id) || self.runner_offline.contains(&id) { continue; }
                self.notified.insert(id);
                fired.push(d.notification);
            }
            fired
        }
        pub fn reset(&mut self) => "Forgets everything." { *self = Self::default(); }
    }
}

methods! {
    fn is_archived(row: &SessionListItem) -> bool { row.archived.value() == Some(&true) }
    fn elicitation_count(row: &SessionListItem) -> u64 { row.pending_elicitations_count.value().copied().unwrap_or(0) }
    fn notification(row: &SessionListItem, kind: NotificationKind) -> AttentionNotification {
        let body = lut! { kind; NotificationKind::Approval => ELICITATION_BODY; NotificationKind::Completed | NotificationKind::Failed => IDLE_BODY; }.to_owned();
        build! { AttentionNotification { session_id: row.id.clone(), kind, title: row.title.value().cloned(), body } }
    }
    pub fn unread_badge_ids(rows: &[SessionListItem], view: &ViewContext, is_unseen: impl Fn(&SessionListItem) -> bool) -> BTreeSet<String> => "Sessions counting toward the app badge." {
        rows.iter().filter(|r| !is_archived(r) && !view.is_viewing(&r.id) && (elicitation_count(r) > 0 || is_unseen(r))).map(|r| r.id.clone()).collect()
    }
}
