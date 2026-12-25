//! The live reducer: response lifecycle, streamed text, commits and decisions.

use std::collections::{BTreeMap, BTreeSet};

use omnigent_protocol::elicitation::{ElicitationRequest, ElicitationResolved};
use omnigent_protocol::events::{
    OutputTextDeltaEvent, ResponseLifecycleEvent, ResponseObject, SessionStatusEvent,
};
use omnigent_protocol::items::ErrorSource;
use omnigent_protocol::{ConversationItem, Field, ServerStreamEvent, SessionStatus};
use serde_json::Value;

use super::ReducerError;
use super::activity::{interrupted_reply, project_item};
use super::ops::{ChangeSet, Journal};
use super::presentation::{EventSection, sections};
use super::state::{
    ActivityKind, ConversationSnapshot, Decision, LIVE_PREFIX, ReportedValue, Row, RowRole,
    SessionEventState, SessionHeader, TurnStatus,
};
use crate::config::session::canonical_harness;
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs};
use crate::sandbox_state::SandboxLaunch;
pub_consts! {
    pub(super) const UNIDENTIFIED: &str = "unidentified";
    const LIVE_RESPONSE_PREFIX: &str = "live:response:";
}
methods! { fn launch_of(state: &SessionEventState) -> Option<SandboxLaunch> { state.sandbox.as_ref().and_then(SandboxLaunch::of) } }

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct Effects {
        pub changed: bool, pub reconcile: bool, pub consumed_item_id: Option<String>, pub consumed_pending_id: Option<String>,
        pub error: Option<String>, pub changed_files_environment: Option<String>, pub browser_action: Option<BrowserActionRequest>, pub journal_entry: Option<Value>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct BrowserActionRequest { pub session_id: String, pub action_id: String, pub action: String, pub args: serde_json::Map<String, Value> }
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct Outcome { pub effects: Effects, pub changes: ChangeSet }
}

impl Effects {
    methods! {
        pub(super) fn changed() -> Self { Self { changed: true, ..Self::default() } }
        pub(super) fn reconcile() -> Self { Self { changed: true, reconcile: true, ..Self::default() } }
    }
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub(super) enum Ending { Completed, Failed, Incomplete, Cancelled, Interrupted }
}

crate::macros::enum_table! {
    impl Ending;
    const fn label;
    {
        Completed => "completed", Failed => "failed", Incomplete => "incomplete",
        Cancelled => "cancelled", Interrupted => "interrupted",
    }
}

pub_structs! {
    #[derive(Debug, Clone)] pub(super) struct Checkpoint { header: SessionHeader, decisions: Vec<Decision> }
    /// Folds live events and authoritative snapshots into a [`ConversationSnapshot`].
    #[derive(Debug, Clone, Default)] pub struct LiveReducer {
        pub(super) snap: ConversationSnapshot, pub(super) response_id: Option<String>, pub(super) segment: u64,
        pub(super) native_indices: BTreeMap<String, u64>, pub(super) retired_native: BTreeSet<String>,
        pub(super) activity_sequence: u64, pub(super) activity_indices: BTreeMap<String, u64>,
        pub(super) activity_buffers: BTreeMap<String, String>, pub(super) active_reasoning: Option<String>,
        pub(super) activity_item_ids: BTreeMap<String, String>, pub(super) retired_activity: BTreeSet<String>,
        pub(super) ended_responses: BTreeSet<String>, pub(super) accepts_response_deltas: bool,
        pub(super) accepts_native_deltas: bool, pub(super) resolved_decisions: BTreeSet<String>,
        pub(super) journal: Journal, pub(super) state_dirty: bool,
        pub(super) published_sections: Vec<EventSection>, pub(super) server_status: TurnStatus,
    }
}

impl LiveReducer {
    methods! {
        #[must_use] pub fn new(mut snapshot: ConversationSnapshot) -> Self => "A reducer over `snapshot`." {
            snapshot.rows.retain(|r| !r.id.starts_with(LIVE_PREFIX));
            let resolved_decisions = snapshot.decisions.iter().filter(|d| d.answered).map(|d| d.id.clone()).collect();
            let published_sections = sections(&snapshot.event_state);
            snapshot.header.sandbox_launch = launch_of(&snapshot.event_state);
            let server_status = snapshot.header.status;
            build! { Self { snap: snapshot, accepts_response_deltas: true, accepts_native_deltas: true, resolved_decisions, published_sections, server_status, ..Self::default() } }
        }
        #[must_use] pub const fn snapshot(&self) -> &ConversationSnapshot => "The current state." { &self.snap }
        #[must_use] pub fn into_snapshot(self) -> ConversationSnapshot => "The current state, consuming the reducer." { self.snap }
        #[must_use] pub fn response_id(&self) -> Option<&str> => "The active response, when one is known." { self.response_id.as_deref() }
        #[must_use] pub fn sections(&self) -> &[EventSection] => "The current session sections." { &self.published_sections }
        pub fn apply(&mut self, event: &ServerStreamEvent) -> Result<Outcome, ReducerError> => "Applies one decoded event.\n# Errors\nA committed item cannot be projected or a consumed input does not decode." {
            let checkpoint = self.checkpoint();
            let result = self.dispatch(event);
            let changes = self.finish(&checkpoint);
            result.map(|effects| Outcome { effects, changes })
        }
        pub(super) fn checkpoint(&self) -> Checkpoint { Checkpoint { header: self.snap.header.clone(), decisions: self.snap.decisions.clone() } }
        pub(super) fn finish(&mut self, checkpoint: &Checkpoint) -> ChangeSet {
            let mut changes = ChangeSet { rows: self.journal.finish(&self.snap.rows), ..ChangeSet::default() };
            self.snap.header.sandbox_launch = launch_of(&self.snap.event_state);
            if self.snap.header != checkpoint.header { changes.header = Some(self.snap.header.clone()); }
            if self.snap.decisions != checkpoint.decisions { changes.decisions = Some(self.snap.decisions.clone()); }
            if std::mem::take(&mut self.state_dirty) {
                let current = sections(&self.snap.event_state);
                if current != self.published_sections { self.published_sections.clone_from(&current); changes.sections = Some(current); }
            }
            changes
        }
        pub fn set_header(&mut self, header: SessionHeader) -> ChangeSet => "Replaces the header (a newer metadata read for the same session)." {
            let cp = self.checkpoint();
            (self.server_status, self.snap.header) = (header.status, header);
            self.finish(&cp)
        }
        pub(super) const fn state(&mut self) -> &mut SessionEventState { self.state_dirty = true; &mut self.snap.event_state }
        pub(super) fn position(&self, id: &str) -> Option<usize> { self.snap.rows.iter().position(|r| r.id == id) }
        pub(super) fn push_row(&mut self, row: Row) { self.journal.structural(&self.snap.rows); self.snap.rows.push(row); }
        pub(super) fn remove_row(&mut self, at: usize) { if at < self.snap.rows.len() { self.journal.structural(&self.snap.rows); self.snap.rows.remove(at); } }
        pub(super) fn row_mut(&mut self, at: usize) -> Option<&mut Row> { let id = self.snap.rows.get(at)?.id.clone(); self.journal.touch(&id); self.snap.rows.get_mut(at) }
        pub(super) fn replace_row(&mut self, at: usize, row: Row) {
            let Some(current) = self.snap.rows.get(at) else { return; };
            if current.id == row.id { self.journal.touch(&row.id); } else { self.journal.structural(&self.snap.rows); }
            if let Some(slot) = self.snap.rows.get_mut(at) { *slot = row; }
        }
        pub(super) fn turn_or_pending(&self, status: TurnStatus) -> TurnStatus { choose! { self.snap.has_pending_decisions() => TurnStatus::NeedsResponse; status } }
        pub(crate) fn is_native_session(&self) -> bool { self.snap.header.settings.as_ref().and_then(|s| s.harness.as_deref()).is_some_and(|h| canonical_harness(Some(h)).ends_with("-native")) }
        pub(super) fn scope_id(&self) -> String { self.response_id.clone().unwrap_or_else(|| self.snap.header.id.clone()) }
        fn text_section_id(&self) -> String { format!("{LIVE_RESPONSE_PREFIX}{}:{}", self.response_id.as_deref().unwrap_or(UNIDENTIFIED), self.segment) }
        fn dispatch(&mut self, event: &ServerStreamEvent) -> Result<Effects, ReducerError> {
            use ServerStreamEvent as E;
            if event_scope(event).is_some_and(|s| s != self.snap.header.id) || self.is_stale_response_event(event) { return Ok(Effects::default()); }
            let effects = lut! { event;
                E::SessionGoalUpdated(e) => Ok(Effects { changed: self.snap.header.merge_goal(Some(&e.observation)), ..Effects::default() });
                E::SessionModel(m) => Ok(self.configuration(&m.model, true));
                E::SessionReasoningEffort(e) => Ok(self.configuration(&e.reasoning_effort, false));
                E::SessionNativeReasoningEffort(e) => {
                    if let Some(r) = ReportedValue::observation(&e.reported_reasoning_effort) && let Some(s) = &mut self.snap.header.settings { s.reported_reasoning_effort = Some(r); }
                    Ok(Effects::changed())
                };
                E::SessionModelOptions(_) | E::SessionAgentChanged(_) => Ok(Effects { reconcile: true, ..Effects::default() });
                E::ResponseCreated(s) | E::ResponseInProgress(s) => Ok(self.start_response(s, false));
                E::ResponseQueued(s) => Ok(self.start_response(s, true));
                E::OutputTextDelta(d) => Ok(self.text_delta(d));
                E::OutputItemDone(d) => self.commit_item(d.item.clone());
                E::SessionInputConsumed(c) => {
                    let mut effects = self.commit_item(c.data.item()?)?;
                    if let Some(id) = &c.data.cleared_pending_id && let Some(at) = self.snap.rows.iter().position(|r| r.startup_delivery.is_some() && r.id == *id) { self.remove_row(at); }
                    effects.consumed_item_id = Some(c.data.item_id.clone());
                    effects.consumed_pending_id.clone_from(&c.data.cleared_pending_id);
                    Ok(effects)
                };
                E::ElicitationRequest(r) => Ok(self.request_decision(r));
                E::ElicitationResolved(r) => Ok(self.resolve_decision(r));
                E::SessionStatus(s) => Ok(self.session_status(s));
                E::ResponseCompleted(e) => Ok(self.end_lifecycle(Ending::Completed, e));
                E::ResponseCancelled(e) => Ok(self.end_lifecycle(Ending::Cancelled, e));
                E::ResponseIncomplete(e) => Ok(self.end_lifecycle(Ending::Incomplete, e));
                E::ResponseFailed(f) => Ok(self.end_response(Ending::Failed, f.response_id(), f.response.as_ref(), f.source.as_ref()));
                E::SessionInterrupted(i) => Ok(self.end_response(Ending::Interrupted, i.response_id(), None, None));
                other => Ok(self.apply_presentation_event(other));
            }?;
            if let Some(error) = &effects.error { self.snap.header.failure_message = Some(error.clone()); }
            Ok(effects)
        }
        fn is_stale_response_event(&self, event: &ServerStreamEvent) -> bool {
            use ServerStreamEvent as E;
            let exempt = matches!(event, E::ResponseCreated(_) | E::ResponseInProgress(_) | E::ResponseQueued(_) | E::OutputItemDone(_))
                || matches!(event, E::OutputTextDelta(d) if d.message_id.is_some());
            !exempt && event.event_type().starts_with("response.") && matches!((event_response_id(event), self.response_id.as_deref()), (Some(id), Some(cur)) if id != cur)
        }
        fn configuration(&mut self, value: &Field<String>, model: bool) -> Effects {
            let reported = lut! { value; Field::Absent => return Effects::default(); Field::Null => ReportedValue::HarnessDefault; Field::Present(v) => ReportedValue::Value { value: v.clone() }; };
            let mut effects = Effects { reconcile: true, ..Effects::default() };
            if let Some(s) = &mut self.snap.header.settings {
                if model { s.observe_model(value); } else { s.reasoning_effort = reported; }
                effects.changed = true;
            }
            effects
        }
        fn start_response(&mut self, start: &ResponseLifecycleEvent, queued: bool) -> Effects {
            if let Some(id) = start.response_id() {
                if self.ended_responses.contains(id) { return Effects::default(); }
                if queued && self.response_id.as_deref().is_some_and(|c| c != id) && self.snap.header.status == TurnStatus::Running { return Effects::default(); }
                if self.response_id.as_deref() != Some(id) {
                    if let Some(prev) = self.response_id.clone() { self.seal_live_content("stopped", true); self.ended_responses.insert(prev); }
                    else { self.adopt_unattributed_text(id); }
                    (self.active_reasoning, self.activity_sequence, self.segment) = (None, 0, 0);
                }
                self.response_id = Some(id.to_owned());
                if let Some(prev) = start.response.as_ref().and_then(|r| r.previous_response_id.as_deref()).filter(|p| *p != id) { self.ended_responses.insert(prev.to_owned()); }
            }
            (self.accepts_response_deltas, self.accepts_native_deltas, self.snap.header.failure_message) = (true, true, None);
            self.state().status = Some(choose! { queued => "queued"; "running" }.to_owned());
            self.snap.header.status = self.turn_or_pending(TurnStatus::Running);
            Effects::changed()
        }
        fn adopt_unattributed_text(&mut self, id: &str) {
            let targets: Vec<usize> = self.snap.rows.iter().enumerate().filter(|(_, r)| r.id.starts_with(LIVE_RESPONSE_PREFIX) && r.is_streaming && r.response_id.is_none()).map(|(i, _)| i).collect();
            for at in targets { if let Some(row) = self.row_mut(at) { row.response_id = Some(id.to_owned()); } }
        }
        fn text_delta(&mut self, delta: &OutputTextDeltaEvent) -> Effects {
            let id = if let Some(message_id) = &delta.message_id {
                if !self.accepts_native_deltas || delta.response_id.as_ref().is_some_and(|r| self.ended_responses.contains(r)) || self.retired_native.contains(message_id) { return Effects::default(); }
                if let Some(index) = delta.index {
                    if self.native_indices.get(message_id).is_some_and(|p| index <= *p) { return Effects::default(); }
                    self.native_indices.insert(message_id.clone(), index);
                }
                format!("{LIVE_PREFIX}{message_id}")
            } else {
                if !self.accepts_response_deltas { return Effects::default(); }
                let id = self.text_section_id();
                if !self.accepts_chunk(delta.index, &id) { return Effects::default(); }
                id
            };
            self.close_reasoning_section();
            if let Some(at) = self.position(&id) {
                if let Some(row) = self.row_mut(at) { row.text.push_str(&delta.delta); row.is_streaming = true; }
            } else if !delta.delta.is_empty() {
                let mut row = Row::text(id.clone(), RowRole::Assistant, delta.delta.clone());
                row.is_streaming = true;
                row.response_id = choose! { delta.message_id.is_some() => delta.response_id.clone(); self.response_id.clone() };
                self.push_row(row);
            }
            if delta.r#final == Some(true) {
                if let Some(at) = self.position(&id) && let Some(row) = self.row_mut(at) { row.is_streaming = false; }
                lut! { &delta.message_id; Some(m) => { self.retired_native.insert(m.clone()); }; None => self.segment += 1; }
            }
            self.snap.header.status = self.turn_or_pending(TurnStatus::Running);
            Effects::changed()
        }
        pub(super) fn accepts_chunk(&mut self, index: Option<u64>, key: &str) -> bool {
            let Some(index) = index else { return true; };
            if self.activity_indices.get(key).is_some_and(|p| index <= *p) { return false; }
            self.activity_indices.insert(key.to_owned(), index);
            true
        }
        fn commit_item(&mut self, mut item: ConversationItem) -> Result<Effects, ReducerError> {
            if item.response_id.is_none() { item.response_id.clone_from(&self.response_id); }
            let Some(row) = project_item(&item)? else { return Ok(self.mark_interrupted_reply(&item)); };
            if self.is_handback_result(&row) {
                let changed = row.call_id.as_deref().is_some_and(|c| self.drop_results_of(c));
                return Ok(Effects { changed, ..Effects::default() });
            }
            let handback = row.is_handback_report().then(|| row.call_id.clone()).flatten();
            self.commit(row);
            if let Some(call) = handback { self.drop_results_of(&call); }
            Ok(Effects::changed())
        }
        pub(super) fn is_handback_result(&self, row: &Row) -> bool { row.activity_kind() == Some(ActivityKind::ToolResult) && row.call_id.as_ref().is_some_and(|c| self.is_handback_call(c)) }
        pub(super) fn is_handback_call(&self, call: &str) -> bool { self.snap.rows.iter().any(|r| r.is_handback_report() && r.call_id.as_deref() == Some(call)) }
        fn drop_results_of(&mut self, call: &str) -> bool {
            let mut dropped = false;
            while let Some(at) = self.snap.rows.iter().position(|r| r.activity_kind() == Some(ActivityKind::ToolResult) && r.call_id.as_deref() == Some(call)) {
                if let Some(p) = self.snap.rows.get(at).cloned() && p.is_ephemeral() { self.retire_preview(&p); }
                self.remove_row(at);
                dropped = true;
            }
            dropped
        }
        pub(super) fn commit(&mut self, mut row: Row) {
            if let Some(at) = self.position(&row.id) { self.replace_row(at, row); return; }
            if let Some(at) = self.snap.rows.iter().position(|p| self.matches_activity(p, &row) || matches_text(p, &row)) {
                if let Some(p) = self.snap.rows.get(at).cloned() { self.retire_preview(&p); }
                self.replace_row(at, row);
                return;
            }
            if let Some(at) = self.snap.rows.iter().position(|e| same_tool_call(e, &row)) {
                if let Some(e) = self.snap.rows.get(at) { row.id.clone_from(&e.id); }
                self.replace_row(at, row);
            } else { self.push_row(row); }
        }
        pub(super) fn matches_activity(&self, preview: &Row, committed: &Row) -> bool {
            let (Some(first), Some(second)) = (&preview.activity, &committed.activity) else { return false; };
            if !preview.is_ephemeral() || first.kind != second.kind { return false; }
            if let (Some(l), Some(r)) = (&preview.response_id, &committed.response_id) && l != r { return false; }
            if let Some(source) = self.activity_item_ids.get(&preview.id) { return *source == committed.id; }
            if let Some(call) = &preview.call_id { return Some(call) == committed.call_id.as_ref(); }
            lut! { first.kind;
                ActivityKind::Reasoning => { let (p, f) = (first.detail("summary").unwrap_or_default(), second.detail("summary").unwrap_or_default()); p.is_empty() || f.starts_with(p) || (!f.is_empty() && p.starts_with(f)) };
                ActivityKind::Compaction => first.status.as_deref() != Some("failed");
                ActivityKind::Error => { let (c1, c2) = (first.detail("code"), second.detail("code")); first.summary == second.summary && (c1.is_none() || c2.is_none() || c1 == c2) };
                _ => false;
            }
        }
        pub(super) fn retire_preview(&mut self, preview: &Row) {
            if preview.activity.is_some() {
                self.retired_activity.insert(preview.id.clone());
                self.activity_buffers.remove(&preview.id);
                if self.active_reasoning.as_deref() == Some(preview.id.as_str()) { self.active_reasoning = None; self.activity_sequence += 1; }
            } else if !preview.id.starts_with(LIVE_RESPONSE_PREFIX) {
                if let Some(id) = preview.id.strip_prefix(LIVE_PREFIX) { self.retired_native.insert(id.to_owned()); }
            } else if preview.id == self.text_section_id() { self.segment += 1; }
        }
        pub(super) fn close_text_section(&mut self) {
            if let Some(at) = self.position(&self.text_section_id()) {
                if let Some(row) = self.row_mut(at) { row.is_streaming = false; }
                self.segment += 1;
            }
        }
        pub(super) fn close_reasoning_section(&mut self) {
            let Some(id) = self.active_reasoning.take() else { return; };
            if let Some(at) = self.position(&id) && let Some(row) = self.row_mut(at) {
                row.is_streaming = false;
                if let Some(a) = &mut row.activity { a.status = Some("completed".to_owned()); }
            }
            self.activity_sequence += 1;
        }
        pub(super) fn seal_live_content(&mut self, status: &str, preserving_native_text: bool) {
            for row in self.snap.rows.iter_mut().filter(|r| r.is_streaming && !(preserving_native_text && is_native_preview(r))) {
                self.journal.touch(&row.id);
                row.is_streaming = false;
                if let Some(a) = &mut row.activity { a.status = Some(status.to_owned()); }
            }
            if self.active_reasoning.take().is_some() { self.activity_sequence += 1; }
        }
        fn request_decision(&mut self, request: &ElicitationRequest) -> Effects {
            let decision = Decision::pending(request.clone(), &self.snap.header.id);
            if self.resolved_decisions.contains(&decision.id) || self.snap.decisions.iter().any(|k| k.id == decision.id && k.answered) { return Effects::default(); }
            self.snap.decisions.retain(|k| k.id != decision.id);
            self.snap.decisions.push(decision);
            self.snap.header.status = TurnStatus::NeedsResponse;
            Effects::changed()
        }
        fn resolve_decision(&mut self, resolved: &ElicitationResolved) -> Effects {
            let id = &resolved.elicitation_id;
            self.resolved_decisions.insert(id.clone());
            if !self.snap.decisions.iter().any(|k| k.id == *id) { return Effects::default(); }
            self.snap.decisions.retain(|k| k.id != *id);
            if !self.snap.has_pending_decisions() {
                self.snap.header.status = choose! { self.accepts_response_deltas && self.response_id.is_some() => TurnStatus::Running; TurnStatus::Idle };
            }
            Effects::reconcile()
        }
        fn session_status(&mut self, event: &SessionStatusEvent) -> Effects {
            let reported = event.response_id.as_deref();
            if matches!(event.status, SessionStatus::Idle | SessionStatus::Failed) && let (Some(r), Some(c)) = (reported, self.response_id.as_deref()) && r != c { return Effects::default(); }
            let mut effects = Effects::changed();
            lut! { &event.status;
                SessionStatus::Running | SessionStatus::Waiting | SessionStatus::Launching => {
                    if reported.is_some_and(|r| self.ended_responses.contains(r)) { return Effects::default(); }
                    if let Some(r) = reported && self.response_id.as_deref() != Some(r) {
                        self.seal_live_content("stopped", true);
                        if let Some(prev) = self.response_id.take() { self.ended_responses.insert(prev); }
                        (self.response_id, self.segment, self.activity_sequence) = (Some(r.to_owned()), 0, 0);
                    }
                    if !self.accepts_response_deltas && reported.is_none() { self.response_id = None; self.segment += 1; }
                    (self.accepts_response_deltas, self.accepts_native_deltas, self.server_status, self.snap.header.status) = (true, true, TurnStatus::Running, TurnStatus::Running);
                };
                SessionStatus::Idle | SessionStatus::Failed => {
                    (self.server_status, self.snap.header.status) = (TurnStatus::Idle, TurnStatus::Idle);
                    self.seal_live_content(choose! { event.status == SessionStatus::Failed => "failed"; "completed" }, false);
                    self.accepts_response_deltas = false;
                    if let Some(id) = reported.map(str::to_owned).or_else(|| self.response_id.clone()) { self.ended_responses.insert(id); }
                    effects.reconcile = true;
                };
                SessionStatus::Unknown { .. } => return Effects::default();
            }
            let state = self.state();
            state.status = Some(event.status.as_str().to_owned());
            if let Field::Present(count) = event.background_task_count {
                (state.background_task_count, state.background_tasks) = (Some(count), Some(event.background_tasks.value().cloned().unwrap_or_default()));
            } else if event.status == SessionStatus::Failed {
                (state.background_task_count, state.background_tasks) = (Some(0), Some(Vec::new()));
            }
            if self.snap.has_pending_decisions() { self.snap.header.status = TurnStatus::NeedsResponse; }
            if let Some(error) = &event.error { effects.error = Some(error.message.clone()); self.present_error(&error.message, Some(&error.code), Some("execution")); }
            effects
        }
        fn end_lifecycle(&mut self, ending: Ending, event: &ResponseLifecycleEvent) -> Effects { self.end_response(ending, event.response_id(), event.response.as_ref(), None) }
        fn end_response(&mut self, ending: Ending, ended: Option<&str>, response: Option<&ResponseObject>, source: Option<&ErrorSource>) -> Effects {
            if let (Some(e), Some(c)) = (ended, self.response_id.as_deref()) && e != c { return Effects::default(); }
            self.observe_end(ending, response);
            self.accepts_response_deltas = false;
            if ending != Ending::Completed {
                self.accepts_native_deltas = false;
                let native: Vec<String> = self.snap.rows.iter().filter(|r| is_native_preview(r)).filter_map(|r| r.id.strip_prefix(LIVE_PREFIX).map(str::to_owned)).collect();
                self.retired_native.extend(native);
            }
            if let Some(id) = ended.map(str::to_owned).or_else(|| self.response_id.clone()) { self.ended_responses.insert(id); }
            self.snap.header.status = self.turn_or_pending(TurnStatus::Idle);
            if matches!(ending, Ending::Cancelled | Ending::Interrupted) { self.mark_interrupted(); }
            let completed = ending == Ending::Completed;
            self.seal_live_content(choose! { completed => "completed"; "stopped" }, completed);
            if !self.snap.has_pending_decisions() && self.snap.rows.iter().any(|r| r.is_streaming) { self.snap.header.status = TurnStatus::Running; }
            if completed && self.server_status == TurnStatus::Running && self.is_native_session() { self.snap.header.status = self.turn_or_pending(TurnStatus::Running); }
            let error = response.and_then(|r| r.error.as_ref());
            let mut message = error.map(|e| e.message.clone());
            if ending == Ending::Incomplete && message.is_none() { message = response.and_then(|r| r.incomplete_details.as_ref()).map(|d| d.reason.clone()); }
            if let Some(msg) = &message { self.present_error(msg, error.map(|e| e.code.as_str()), source.map(ErrorSource::as_str)); }
            Effects { changed: true, reconcile: true, error: message, ..Effects::default() }
        }
        fn mark_interrupted_reply(&mut self, item: &ConversationItem) -> Effects {
            if !item.is_interrupt_marker() { return Effects::default(); }
            let Some(at) = interrupted_reply(&self.snap.rows) else { return Effects::default(); };
            if self.snap.rows.get(at).is_some_and(|r| r.interrupted) { return Effects::default(); }
            if let Some(row) = self.row_mut(at) { row.interrupted = true; }
            Effects::changed()
        }
        fn mark_interrupted(&mut self) {
            let response = self.response_id.clone();
            if let Some(at) = self.snap.rows.iter().rposition(|r| r.role == RowRole::Assistant && (r.is_streaming || (response.is_some() && r.response_id == response))) && let Some(row) = self.row_mut(at) {
                row.interrupted = true;
            }
        }
        fn observe_end(&mut self, ending: Ending, response: Option<&ResponseObject>) {
            let state = self.state();
            state.status = Some(ending.label().to_owned());
            if let Some(tokens) = response.and_then(|r| r.usage.as_ref()).and_then(|u| u.context_tokens.or(u.total_tokens)) { state.context_tokens = Some(tokens); }
        }
    }
}
methods! {
    pub(super) fn is_native_preview(row: &Row) -> bool { row.id.starts_with(LIVE_PREFIX) && !row.id.starts_with(LIVE_RESPONSE_PREFIX) && row.activity.is_none() }
    pub(super) fn same_tool_call(earlier: &Row, committed: &Row) -> bool {
        let tool = |r: &Row| matches!(r.activity_kind(), Some(ActivityKind::ToolCall | ActivityKind::ToolResult | ActivityKind::NativeTool));
        !earlier.is_ephemeral() && tool(earlier) && earlier.activity_kind() == committed.activity_kind() && earlier.call_id.is_some() && earlier.call_id == committed.call_id && earlier.response_id.is_some() && earlier.response_id == committed.response_id
    }
    pub(super) fn matches_text(preview: &Row, committed: &Row) -> bool {
        if !preview.id.starts_with(LIVE_PREFIX) || preview.role != RowRole::Assistant || preview.activity.is_some() || committed.role != RowRole::Assistant || committed.activity.is_some() { return false; }
        if let (Some(a), Some(b)) = (&preview.response_id, &committed.response_id) && a != b { return false; }
        if preview.id.strip_prefix(LIVE_PREFIX) == Some(committed.id.as_str()) { return true; }
        if preview.text.is_empty() || committed.text.is_empty() { return false; }
        committed.text.starts_with(&preview.text) || preview.text.starts_with(&committed.text)
    }
    pub(super) fn event_scope(event: &ServerStreamEvent) -> Option<&str> {
        use ServerStreamEvent as E;
        macro_rules! scopes {
            ($($c:ident),+ ; $($s:ident),+) => {
                match event {
                    $(E::$c(e) => e.conversation_id.as_deref(),)+
                    E::SessionGoalUpdated(e) => Some(e.conversation_id.as_str()),
                    $(E::$s(e) => e.session_id.as_deref(),)+
                    E::Unknown { raw, .. } => value_str(raw, &["conversation_id"]).or_else(|| value_str(raw, &["session_id"])),
                    _ => None,
                }
            };
        }
        scopes! {
            SessionStatus, SessionBackgroundTasks, SessionJournalAppended, SessionUsage, SessionModel,
            SessionReasoningEffort, SessionNativeReasoningEffort, SessionTitle, SessionCollaborationMode,
            SessionPermissionMode, SessionCodexApprovalMode, SessionAgentChanged, SessionTodos,
            SessionTerminalPending, SessionSandboxStatus, SessionMcpStartup, SessionModelOptions,
            SessionCreated, SessionSuperseded, SessionBtwSidechat, SessionPresence,
            SessionChildSessionUpdated, PolicyDenied;
            SessionResourceDeleted, SessionChangedFilesInvalidated, SessionTerminalActivity,
            TurnStarted, TurnCompleted, TurnCancelled, TurnFailed
        }
    }
    pub(super) fn event_response_id(event: &ServerStreamEvent) -> Option<&str> {
        use ServerStreamEvent as E;
        lut! { event;
            E::OutputTextDelta(e) => e.response_id.as_deref();
            E::ReasoningTextDelta(e) | E::ReasoningSummaryTextDelta(e) => e.response_id.as_deref();
            E::ResponseCreated(e) | E::ResponseQueued(e) | E::ResponseInProgress(e) | E::ResponseCompleted(e) | E::ResponseCancelled(e) | E::ResponseIncomplete(e) => e.response_id();
            E::ResponseFailed(e) => e.response_id();
            E::SessionInterrupted(e) => e.response_id();
            E::Unknown { raw, .. } => value_str(raw, &["response_id"]).or_else(|| value_str(raw, &["response", "id"])).or_else(|| value_str(raw, &["data", "response_id"]));
            _ => None;
        }
    }
}
fn value_str<'a>(value: &'a Value, path: &[&str]) -> Option<&'a str> {
    path.iter()
        .try_fold(value, |v, k| v.get(*k))
        .and_then(Value::as_str)
}
