use std::future::poll_fn;
use std::task::Poll;

use futures::future::join_all;

use super::families::{BatchRoute, batch_routes, family_changed_by, nested_member_refusal};
use super::requests::{FailedWrite, acknowledgement, refused_write, uncertain_ack};
use super::sessions::{EditRequest, SessionChange, decode_snapshot_value, edit_request};
use super::{ClientCore, ClientEvent, SessionError, State, lock};
use crate::http::{HttpResponse, HttpTransport};
use crate::intents::{
    Begun, Departure, IntentId, IntentTimer, IntentTimerKind, SessionPatch, Turn, WritePolicy,
};
use crate::realtime::ConnectionState;
use crate::sessions::SessionSummary;

pub(super) struct Lane<'core, T: HttpTransport> {
    core: &'core ClientCore<T>,
    scope: String,
    session_id: String,
    intent: IntentId,
    policy: WritePolicy,
    hold: IntentTimerKind,
    settled: bool,
}
pub(super) enum Sent<R> {
    Answered(R),
    Superseded(Box<SessionSummary>),
}
pub(super) enum Step<'core, T: HttpTransport> {
    Send(Lane<'core, T>),
    Unneeded(Box<SessionSummary>),
}
pub(super) struct PlannedEdit<'core, T: HttpTransport> {
    request: EditRequest,
    step: Step<'core, T>,
    family: Option<String>,
    carried: Vec<Lane<'core, T>>,
}

impl<T: HttpTransport> Drop for Lane<'_, T> {
    fn drop(&mut self) {
        if self.settled {
            return;
        }
        {
            let mut state = lock(&self.core.state);
            if state
                .intents
                .abandon(&self.scope, &self.session_id, self.intent)
            {
                state.republish(&self.scope, &self.session_id);
            }
        }
        self.core.dispatch();
    }
}

impl<T: HttpTransport> Lane<'_, T> {
    pub(super) async fn send<R, Write: Future<Output = Result<R, FailedWrite>>>(
        &mut self,
        write: impl Fn(bool) -> Write,
    ) -> Result<Sent<R>, SessionError> {
        let mut lost: Option<SessionError> = None;
        loop {
            let departure = poll_fn(|cx| {
                let turn = lock(&self.core.state).intents.turn(
                    &self.scope,
                    &self.session_id,
                    self.intent,
                    cx.waker(),
                );
                match turn {
                    Turn::Go => Poll::Ready(None),
                    Turn::Left(d) => Poll::Ready(Some(d)),
                    Turn::Wait => Poll::Pending,
                }
            })
            .await;
            if let Some(departure) = departure {
                self.settled = true;
                return match departure {
                    Departure::Superseded(row) => Ok(Sent::Superseded(row)),
                    Departure::Gone => Err(SessionError::SessionNotFound {
                        session_id: self.session_id.clone(),
                    }),
                    Departure::GaveUp => Err(lost.unwrap_or(SessionError::Offline)),
                };
            }
            let link_returns = {
                let state = lock(&self.core.state);
                if state.scope_id().as_deref() != Some(self.scope.as_str()) {
                    return Err(SessionError::NotConnected);
                }
                state.link_returns
            };
            let failed = match write(lost.is_some()).await {
                Ok(answer) => return Ok(Sent::Answered(answer)),
                Err(failed) => failed,
            };
            let again = failed.link_lost
                && self.policy == WritePolicy::Replayable
                && lost.is_none()
                && self.awaits_link(link_returns);
            if !again {
                return Err(failed.error);
            }
            lost = Some(failed.error);
        }
    }

    fn awaits_link(&self, link_returns_before: u64) -> bool {
        {
            let mut state = lock(&self.core.state);
            if !state.link_watched {
                return false;
            }
            if state.link_returns == link_returns_before
                && state
                    .intents
                    .mark_unclear(&self.scope, &self.session_id, self.intent)
            {
                state.events.push(ClientEvent::IntentTimerRequested {
                    timer: IntentTimer {
                        intent: self.intent,
                        kind: IntentTimerKind::Unclear,
                    },
                });
            }
        }
        self.core.dispatch();
        true
    }

    fn settle_carried(&mut self, state: &mut State, read: Option<&SessionSummary>) {
        let shown = read.cloned().or_else(|| {
            state
                .summaries
                .get(&self.session_id)
                .map(|row| state.intents.overlay(&self.scope, row))
        });
        if let Some(row) = shown {
            self.confirm(state, &row);
        }
        self.settled = true;
        state
            .intents
            .abandon(&self.scope, &self.session_id, self.intent);
    }

    fn confirm(&mut self, state: &mut State, answered: &SessionSummary) {
        self.settled = true;
        if state
            .intents
            .confirm(&self.scope, &self.session_id, self.intent, answered)
        {
            state.events.push(ClientEvent::IntentTimerRequested {
                timer: IntentTimer {
                    intent: self.intent,
                    kind: self.hold,
                },
            });
        }
    }
}

impl_fns! {
    State {
        pub(super) fn shown_rows(&self, rows: Vec<SessionSummary>) -> Vec<SessionSummary> => {
            if self.intents.is_empty() { return rows; }
            let Some(scope) = self.scope_id() else { return rows; };
            rows.iter().filter_map(|row| self.intents.project(&scope, row)).collect()
        };
        pub(super) fn republish(&mut self, scope: &str, session_id: &str) => {
            if self.scope_id().as_deref() != Some(scope) { return; }
            if let Some(row) = self.summaries.get(session_id).cloned() {
                self.events.push(ClientEvent::SessionsChanged { sessions: vec![row] });
            }
        };
        pub(super) fn settle_intents(&mut self, row: &SessionSummary) => {
            if !self.intents.is_empty() && let Some(scope) = self.scope_id() { self.intents.settle(&scope, row); }
        };
        pub(super) fn drop_intents(&mut self, session_id: &str) => {
            if !self.intents.is_empty() && let Some(scope) = self.scope_id() { self.intents.drop_session(&scope, session_id); }
        };
        fn edit_scope(&self) -> Result<String, SessionError> => {
            let scope = self.scope()?;
            if self.link_down { return Err(SessionError::Offline); }
            Ok(scope)
        };
    }
}

client_methods! {
    pub fn updates_link_changed(&self, link: &ConnectionState) => {
        {
            let mut state = lock(&self.state);
            state.link_watched = true;
            match link {
                ConnectionState::Live => {
                    state.link_down = false;
                    state.link_returns = state.link_returns.wrapping_add(1);
                    state.intents.link_returned();
                }
                ConnectionState::Reconnecting { failures, .. } if *failures > 0 => state.link_down = true,
                ConnectionState::Failed { .. } => state.link_down = true,
                ConnectionState::Idle | ConnectionState::Connecting | ConnectionState::Reconnecting { .. }
                | ConnectionState::Closed | ConnectionState::Stopped => {}
            }
        }
        self.dispatch();
    };
    pub fn intent_timer_elapsed(&self, timer: IntentTimer) => {
        {
            let mut state = lock(&self.state);
            let ended = state.intents.patch(timer.intent).cloned();
            if let Some((scope, session_id)) = state.intents.timer_elapsed(timer) {
                let masked = timer.kind == IntentTimerKind::ReindexHold
                    && ended.zip(state.summaries.get(&session_id)).is_some_and(|(p, r)| !p.agrees_with(r));
                if masked { state.events.push(ClientEvent::InventoryInvalidated); }
                state.republish(&scope, &session_id);
            }
        }
        self.dispatch();
    };
    fn plan [R] (&self, plan: impl FnOnce(&mut State, &mut Vec<SessionSummary>) -> R) -> R => {
        let planned;
        {
            let mut state = lock(&self.state);
            let mut shown = Vec::new();
            planned = plan(&mut state, &mut shown);
            if !shown.is_empty() { state.events.push(ClientEvent::SessionsChanged { sessions: shown }); }
        }
        self.dispatch();
        planned
    };
    fn begin(&self, state: &mut State, session_id: &str, patch: SessionPatch, policy: WritePolicy) -> Result<Step<'_, T>, SessionError> =>
        Ok(self.begin_in(state, state.edit_scope()?, session_id, patch, policy));
    fn begin_in(&self, state: &mut State, scope: String, session_id: &str, patch: SessionPatch, policy: WritePolicy) -> Step<'_, T> => {
        let hold = patch.hold();
        match state.intents.begin(&scope, session_id, patch, state.summaries.get(session_id)) {
            Begun::Recorded(intent) => Step::Send(Lane {
                core: self, scope, session_id: session_id.to_owned(), intent, policy, hold, settled: false,
            }),
            Begun::Unneeded(row) => Step::Unneeded(row),
        }
    };
    fn plan_edit(&self, state: &mut State, session_id: &str, change: SessionChange, shown: &mut Vec<SessionSummary>) -> Result<PlannedEdit<'_, T>, SessionError> => {
        let cached = state.summaries.get(session_id);
        let family = family_changed_by(&change, cached);
        let request = edit_request(session_id, change, cached)?;
        let step = self.begin(state, session_id, request.patch.clone(), WritePolicy::Replayable)?;
        shown.extend(state.summaries.get(session_id).cloned());
        let mut carried = Vec::new();
        if let SessionPatch::Project(_) = &request.patch && let Some(family_id) = &family && let Some(scope) = state.scope_id() {
            for member in state.family_members(family_id, session_id) {
                if let Step::Send(lane) = self.begin_in(state, scope.clone(), &member, request.patch.clone(), WritePolicy::Replayable) {
                    carried.push(lane);
                }
                shown.extend(state.summaries.get(&member).cloned());
            }
        }
        Ok(PlannedEdit { request, step, family, carried })
    };
    pub(super) fn plan_edits(&self, edits: Vec<(String, SessionChange)>) -> Vec<Result<PlannedEdit<'_, T>, SessionError>> =>
        self.plan(|state, shown| edits.into_iter().map(|(id, change)| self.plan_edit(state, &id, change, shown)).collect());
    pub(super) async fn edit(&self, session_id: &str, change: SessionChange) -> SessionSummary => {
        let planned = self.plan(|state, shown| self.plan_edit(state, session_id, change, shown))?;
        self.run_edit(planned).await
    };
    pub(super) async fn run_edit(&self, planned: PlannedEdit<'_, T>) -> SessionSummary => {
        let PlannedEdit { request, step, family, mut carried } = planned;
        let mut lane = match step { Step::Send(lane) => lane, Step::Unneeded(row) => return Ok(*row) };
        let session_id = request.session_id.as_str();
        let path = format!("/v1/sessions/{session_id}");
        let (route, body) = (path.as_str(), &request.body);
        let write = move |_retried: bool| async move {
            let prepared = self.prepare("PATCH", route, &[], Some(body))?;
            let epoch = lock(&self.state).metadata_epoch(session_id);
            let response: HttpResponse = self.write_or_lose(prepared).await?;
            Ok::<_, FailedWrite>((response, epoch))
        };
        let sent = lane.send(write).await.map_err(|error| match error {
            SessionError::Rejected { status: 404, .. } if request.names_project => error,
            other => refused_write(session_id)(other),
        })?;
        let (response, epoch) = match sent { Sent::Answered(answer) => answer, Sent::Superseded(row) => return Ok(*row) };
        let decoded = decode_snapshot_value(acknowledgement(&path, &response)?).map_err(uncertain_ack(&path))?;
        let shown = {
            let mut state = lock(&self.state);
            let updated = state.accept_projection(&decoded.projection, epoch)?;
            lane.confirm(&mut state, &updated);
            state.events.push(ClientEvent::SessionsChanged { sessions: vec![updated.clone()] });
            state.request_rehydration(session_id);
            state.intents.overlay(&lane.scope, &updated)
        };
        if let Some(family_id) = family {
            let refreshed = self.refresh_family(&family_id, session_id).await;
            let mut state = lock(&self.state);
            for member in &mut carried { member.settle_carried(&mut state, refreshed.get(&member.session_id)); }
        }
        Ok(shown)
    };
    pub async fn edit_sessions(&self, edits: Vec<(String, SessionChange)>) -> raw Vec<Result<SessionSummary, SessionError>> => {
        let routes = {
            let state = lock(&self.state);
            batch_routes(&edits, |id| state.summaries.get(id).cloned())
        };
        let ids: Vec<String> = edits.iter().map(|(id, _)| id.clone()).collect();
        let sendable = edits.into_iter().zip(&routes).filter(|(_, r)| **r == BatchRoute::Send).map(|(e, _)| e).collect();
        let mut answers = join_all(self.plan_edits(sendable).into_iter().map(|p| async move { dispatch!(self, self.run_edit(p?).await) })).await.into_iter();
        let sent: Vec<Option<Result<SessionSummary, SessionError>>> = routes.iter().map(|r| (*r == BatchRoute::Send).then(|| answers.next()).flatten()).collect();
        routes.iter().zip(&ids).zip(&sent).map(|((route, id), answer)| match (route, answer) {
            (_, Some(answer)) => answer.clone(),
            (BatchRoute::CarriedBy(rep), None) => match sent.get(*rep) { Some(Some(Err(e))) => Err(e.clone()), _ => self.shown_row(id) },
            _ => Err(nested_member_refusal()),
        }).collect()
    };
    fn shown_row(&self, session_id: &str) -> Result<SessionSummary, SessionError> => {
        let state = lock(&self.state);
        state.summaries.get(session_id).cloned().and_then(|row| state.shown_rows(vec![row]).pop())
            .ok_or_else(|| SessionError::SessionNotFound { session_id: session_id.to_owned() })
    };
    pub(super) fn hide_row(&self, session_id: &str) -> Result<Step<'_, T>, SessionError> => self.plan(|state, _| {
        let step = self.begin(state, session_id, SessionPatch::Removed, WritePolicy::Replayable)?;
        if state.summaries.contains_key(session_id) { state.events.push(ClientEvent::SessionsRemoved { ids: vec![session_id.to_owned()] }); }
        Ok(step)
    });
    pub(super) async fn remove_hidden(&self, hidden: Step<'_, T>, path: &str, query: &[(&'static str, String)]) -> () => {
        let Step::Send(mut lane) = hidden else { return Ok(()); };
        let delete = move |retried: bool| async move {
            let prepared = self.prepare("DELETE", path, query, None)?;
            match self.write_or_lose(prepared).await {
                Err(failed) if retried && failed.is_not_found() => Ok(()),
                other => other.map(|_| ()),
            }
        };
        if matches!(lane.send(delete).await?, Sent::Answered(())) {
            lane.settled = true;
            self.forget(&lane.session_id);
        }
        Ok(())
    };
}

#[cfg(test)]
#[path = "intent_lanes_tests.rs"]
mod tests;
