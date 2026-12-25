//! Intent ledger for edits to a session's list row that show before the server answers.

use std::collections::BTreeMap;
use std::mem::discriminant;
use std::task::Waker;

use crate::macros::{build, lut, methods, pub_consts, pub_enums, pub_structs};
use crate::sessions::SessionSummary;

pub_consts! {
    pub const INTENT_HOLD_MS: u64 = 12_000 => "How long an accepted intent keeps masking its field: three of the list socket's 4 s rescans.";
    pub const UNCLEAR_INTENT_LIMIT_MS: u64 = 30_000 => "How long an intent whose write was lost with the link waits for the link to return.";
    pub const REINDEX_HOLD_MS: u64 = 60_000 => "How long an accepted mute outranks every server row.";
}

/// Identifies one intent. Ids are unique within one ledger.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct IntentId(u64);

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum SessionPatch { Title(String), Pin(Option<String>), Archived(bool), Project(Option<String>), Removed, Muted(bool) }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum WritePolicy { Replayable, AtMostOnce }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum IntentState { Queued, InFlight, Unclear, Held }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum Departure { Superseded(Box<SessionSummary>), Gone, GaveUp }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum Turn { Go, Wait, Left(Departure) }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum Begun { Recorded(IntentId), Unneeded(Box<SessionSummary>) }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum IntentTimerKind { Hold, ReindexHold, Unclear }
}

pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub struct IntentTimer { pub intent: IntentId, pub kind: IntentTimerKind }
    #[derive(Debug)] struct SessionIntent { id: IntentId, patch: SessionPatch, state: IntentState, waker: Option<Waker> }
    /// Pending list-row intents, keyed by scope and then session.
    #[derive(Debug, Default)] pub struct IntentLedger { next_id: u64, lanes: BTreeMap<String, BTreeMap<String, Lane>>, departed: BTreeMap<IntentId, Departure> }
}

type Lane = Vec<SessionIntent>;

impl IntentId {
    methods! { #[must_use] pub const fn get(self) -> u64 => "The raw id, for logging and FFI mirrors." { self.0 } }
}

impl SessionPatch {
    methods! {
        fn same_field(&self, other: &Self) -> bool { discriminant(self) == discriminant(other) }
        #[must_use] pub const fn hold(&self) -> IntentTimerKind => "The hold after the server accepts it." {
            lut! { self; Self::Muted(_) => IntentTimerKind::ReindexHold; _ => IntentTimerKind::Hold; }
        }
        pub fn apply(&self, row: &mut SessionSummary) => "Writes the change onto `row`." {
            match self {
                Self::Title(title) => row.title.clone_from(title),
                Self::Pin(stamp) => {
                    row.is_pinned = stamp.is_some();
                    row.pin_stamp.clone_from(stamp);
                    let id = row.id.as_str();
                    if let Some(f) = row.family.as_mut().filter(|f| !f.nests(id)) { f.pinned = stamp.is_some(); f.pinned_at.clone_from(stamp); }
                }
                Self::Archived(archived) => { row.is_archived = *archived; if *archived { row.is_pinned = false; row.pin_stamp = None; } }
                Self::Project(project_id) => { row.project_id.clone_from(project_id); row.project_label = None; }
                Self::Removed => {}
                Self::Muted(muted) => row.is_muted = *muted,
            }
        }
        #[must_use] pub fn agrees_with(&self, row: &SessionSummary) -> bool => "Whether `row` already says what this change asks for." {
            lut! { self;
                Self::Title(t) => row.title == *t;
                Self::Pin(s) => row.pin_stamp == *s;
                Self::Archived(a) => row.is_archived == *a && !(*a && row.is_pinned);
                Self::Project(p) => row.project_id == *p && row.project_label.is_none();
                Self::Removed => false;
                Self::Muted(m) => row.is_muted == *m;
            }
        }
    }
}

impl IntentTimer {
    methods! {
        #[must_use] pub const fn delay_ms(self) -> u64 => "How long to wait before reporting the timer back." {
            lut! { self.kind; IntentTimerKind::Hold => INTENT_HOLD_MS; IntentTimerKind::ReindexHold => REINDEX_HOLD_MS; IntentTimerKind::Unclear => UNCLEAR_INTENT_LIMIT_MS; }
        }
    }
}

impl SessionIntent {
    methods! {
        fn is_active(&self) -> bool { self.state != IntentState::Held }
        fn wake(&mut self) { if let Some(w) = self.waker.take() { w.wake(); } }
    }
}

impl IntentLedger {
    methods! {
        #[must_use] pub fn new() -> Self => "An empty ledger." { Self::default() }
        #[must_use] pub fn is_empty(&self) -> bool => "Whether no intent is pending or held." { self.lanes.is_empty() }
        fn lane(&self, scope: &str, session_id: &str) -> Option<&Lane> { self.lanes.get(scope)?.get(session_id) }
        fn lane_mut(&mut self, scope: &str, session_id: &str) -> Option<&mut Lane> { self.lanes.get_mut(scope)?.get_mut(session_id) }
        fn prune(&mut self) { self.lanes.retain(|_, ss| { ss.retain(|_, l| !l.is_empty()); !ss.is_empty() }); }
        pub fn begin(&mut self, scope: &str, session_id: &str, patch: SessionPatch, base: Option<&SessionSummary>) -> Begun => "Records the intent to apply `patch` to the session whose server row is `base`." {
            let lane = self.lanes.entry(scope.to_owned()).or_default().entry(session_id.to_owned()).or_default();
            let queued = lane.iter().position(|i| i.state == IntentState::Queued && i.patch.same_field(&patch));
            let mut unneeded = None;
            if let (Some(index), Some(base)) = (queued, base) {
                let mut replaced = lane.remove(index);
                replaced.wake();
                let restores = patch.agrees_with(&overlay(lane.get(..index).unwrap_or_default(), base));
                let mut row = overlay(lane, base);
                if restores { unneeded = Some(Box::new(row.clone())); } else { patch.apply(&mut row); }
                self.departed.insert(replaced.id, Departure::Superseded(Box::new(row)));
            }
            if let Some(row) = unneeded { self.prune(); return Begun::Unneeded(row); }
            let id = IntentId(self.next_id);
            self.next_id = self.next_id.wrapping_add(1);
            if let Some(lane) = self.lane_mut(scope, session_id) {
                lane.push(build! { SessionIntent { id, patch, state: IntentState::Queued, waker: None } });
            }
            Begun::Recorded(id)
        }
        pub fn turn(&mut self, scope: &str, session_id: &str, id: IntentId, waker: &Waker) -> Turn => "Whether the caller of `id` may send its write." {
            if let Some(d) = self.departed.remove(&id) { return Turn::Left(d); }
            let Some(lane) = self.lane_mut(scope, session_id) else { return Turn::Left(Departure::Gone); };
            let first = lane.iter().find(|i| i.is_active()).map(|i| i.id);
            let Some(intent) = lane.iter_mut().find(|i| i.id == id) else { return Turn::Left(Departure::Gone); };
            match intent.state {
                IntentState::Queued if first == Some(id) => { intent.state = IntentState::InFlight; Turn::Go }
                IntentState::InFlight => Turn::Go,
                IntentState::Queued | IntentState::Unclear | IntentState::Held => { intent.waker = Some(waker.clone()); Turn::Wait }
            }
        }
        #[must_use] pub fn state(&self, scope: &str, session_id: &str, id: IntentId) -> Option<IntentState> => "The state of `id`, while it is in the ledger." {
            self.lane(scope, session_id)?.iter().find(|i| i.id == id).map(|i| i.state)
        }
        pub fn mark_unclear(&mut self, scope: &str, session_id: &str, id: IntentId) -> bool => "Marks the in-flight `id` as lost with the link." {
            let Some(intent) = self.lane_mut(scope, session_id).and_then(|l| l.iter_mut().find(|i| i.id == id)).filter(|i| i.state == IntentState::InFlight) else { return false; };
            intent.state = IntentState::Unclear;
            true
        }
        pub fn link_returned(&mut self) => "The link returned: every intent whose write was lost goes again." {
            for intent in self.lanes.values_mut().flat_map(BTreeMap::values_mut).flatten().filter(|i| i.state == IntentState::Unclear) {
                intent.state = IntentState::InFlight;
                intent.wake();
            }
        }
        pub fn confirm(&mut self, scope: &str, session_id: &str, id: IntentId, answered: &SessionSummary) -> bool => "The server accepted `id` and answered with `answered`." {
            let Some(lane) = self.lane_mut(scope, session_id) else { return false; };
            let Some(index) = lane.iter().position(|i| i.id == id) else { return false; };
            let mut confirmed = lane.remove(index);
            lane.retain(|i| i.is_active() || !i.patch.same_field(&confirmed.patch));
            let held = confirmed.patch.agrees_with(answered);
            if held {
                confirmed.state = IntentState::Held;
                confirmed.waker = None;
                let ahead = lane.iter().take_while(|i| !i.is_active()).count();
                lane.insert(ahead, confirmed);
            }
            wake_all(lane);
            self.prune();
            held
        }
        pub fn abandon(&mut self, scope: &str, session_id: &str, id: IntentId) -> bool => "Drops `id` because its write was refused or its caller went away." {
            self.departed.remove(&id);
            let Some(lane) = self.lane_mut(scope, session_id) else { return false; };
            let Some(index) = lane.iter().position(|i| i.id == id && i.is_active()) else { return false; };
            lane.remove(index);
            wake_all(lane);
            self.prune();
            true
        }
        pub fn settle(&mut self, scope: &str, row: &SessionSummary) => "A server row for the session arrived: held intents it agrees with are done, except reindex holds." {
            let Some(lane) = self.lane_mut(scope, &row.id) else { return; };
            lane.retain(|i| i.is_active() || i.patch.hold() == IntentTimerKind::ReindexHold || !i.patch.agrees_with(row));
            self.prune();
        }
        pub fn drop_session(&mut self, scope: &str, session_id: &str) => "The session left the server: its intents are dropped and waiting callers told [`Departure::Gone`]." {
            let Some(lane) = self.lanes.get_mut(scope).and_then(|s| s.remove(session_id)) else { return; };
            for mut intent in lane {
                if matches!(intent.state, IntentState::Queued | IntentState::Unclear) { self.departed.insert(intent.id, Departure::Gone); intent.wake(); }
            }
            self.prune();
        }
        pub fn timer_elapsed(&mut self, timer: IntentTimer) -> Option<(String, String)> => "The host's `timer` fired." {
            let waits_in = lut! { timer.kind; IntentTimerKind::Hold | IntentTimerKind::ReindexHold => IntentState::Held; IntentTimerKind::Unclear => IntentState::Unclear; };
            let (scope, session_id) = self.lanes.iter().find_map(|(sc, ss)| {
                ss.iter().find(|(_, l)| l.iter().any(|i| i.id == timer.intent && i.state == waits_in))
                    .map(|(sid, _)| (sc.clone(), sid.clone()))
            })?;
            let lane = self.lane_mut(&scope, &session_id)?;
            let index = lane.iter().position(|i| i.id == timer.intent)?;
            let mut ended = lane.remove(index);
            if timer.kind == IntentTimerKind::Unclear { self.departed.insert(ended.id, Departure::GaveUp); ended.wake(); }
            if let Some(lane) = self.lane_mut(&scope, &session_id) { wake_all(lane); }
            self.prune();
            Some((scope, session_id))
        }
        #[must_use] pub fn patch(&self, intent: IntentId) -> Option<&SessionPatch> => "The change `intent` makes, while it is in the ledger." {
            self.lanes.values().flat_map(BTreeMap::values).flatten().find(|e| e.id == intent).map(|e| &e.patch)
        }
        #[must_use] pub fn overlay(&self, scope: &str, base: &SessionSummary) -> SessionSummary => "`base` with the session's intents applied in order." {
            self.lane(scope, &base.id).map_or_else(|| base.clone(), |l| overlay(l, base))
        }
        #[must_use] pub fn project(&self, scope: &str, base: &SessionSummary) -> Option<SessionSummary> => "What the list shows for `base`, or `None` while an intent removes it." {
            let Some(lane) = self.lane(scope, &base.id) else { return Some(base.clone()); };
            (!lane.iter().any(|i| i.patch == SessionPatch::Removed)).then(|| overlay(lane, base))
        }
    }
}

methods! {
    fn wake_all(lane: &mut Lane) { for intent in lane { intent.wake(); } }
    fn overlay(lane: &[SessionIntent], base: &SessionSummary) -> SessionSummary {
        let mut row = base.clone();
        for intent in lane { intent.patch.apply(&mut row); }
        row
    }
}

#[cfg(test)]
#[path = "intents_tests.rs"]
mod tests;
