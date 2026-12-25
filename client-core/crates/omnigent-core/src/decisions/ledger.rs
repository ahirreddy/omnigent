//! The decision cards one session shows.

use std::borrow::Borrow;
use std::collections::VecDeque;

use omnigent_protocol::{
    ElicitationRequest, ElicitationResolution, ElicitationResolved, ServerStreamEvent,
};

use super::Decision;
use super::resolve::{DecisionError, DecisionResponse, ResolveRequest};
use crate::macros::{build, lut, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    pub const MAX_RETIRED_IDS: usize = 512 => "How many retired ids a session remembers.";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq)] pub enum DecisionState { Pending, Answered(DecisionResponse) }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum RequestOutcome { Added, Replaced, Stale }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum ResolvedOutcome { Retired(ElicitationResolution), Unknown }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum DecisionEventOutcome { Request(RequestOutcome), Resolved(ResolvedOutcome) }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq)] pub struct DecisionEntry { pub decision: Decision, pub state: DecisionState }
    #[derive(Debug, Clone, PartialEq)] pub struct SessionDecisions => "The cards one session shows." { session_id: String, entries: Vec<DecisionEntry>, retired: VecDeque<String> }
}

impl SessionDecisions {
    methods! {
        #[must_use] pub fn new(session_id: impl Into<String>) -> Self => "No cards, for `session_id`." {
            build! { Self { session_id: session_id.into(), entries: Vec::new(), retired: VecDeque::new() } }
        }
        #[must_use] pub fn session_id(&self) -> &str => "The carrying session." { &self.session_id }
        #[must_use] pub fn entries(&self) -> &[DecisionEntry] => "Every card this session shows, in arrival order." { &self.entries }
        pub fn pending(&self) -> impl Iterator<Item = &Decision> => "Cards waiting for an answer." {
            self.entries.iter().filter(|e| e.state == DecisionState::Pending).map(|e| &e.decision)
        }
        #[must_use] pub fn needs_response(&self) -> bool => "Whether any card waits for an answer." { self.pending().next().is_some() }
        #[must_use] pub fn is_retired(&self, id: &str) -> bool => "Whether `id` was retired." { self.retired.iter().any(|r| r == id) }
        fn retire(&mut self, id: &str) {
            if !self.is_retired(id) {
                self.retired.push_back(id.to_owned());
                while self.retired.len() > MAX_RETIRED_IDS { self.retired.pop_front(); }
            }
        }
        fn position(&self, id: &str) -> Option<usize> { self.entries.iter().position(|e| e.decision.id == id) }
        pub fn apply_request(&mut self, request: &ElicitationRequest) -> RequestOutcome => "Applies a request from stream or snapshot." {
            let decision = Decision::from_request(request, &self.session_id);
            if self.is_retired(&decision.id) { return RequestOutcome::Stale; }
            let entry = build! { DecisionEntry { decision, state: DecisionState::Pending } };
            lut! { self.position(&entry.decision.id);
                None => { self.entries.push(entry); RequestOutcome::Added };
                Some(i) => lut! { self.entries.get_mut(i);
                    Some(existing) if existing.state == DecisionState::Pending || entry.decision.awaits_redelivery() => { *existing = entry; RequestOutcome::Replaced };
                    _ => RequestOutcome::Stale;
                };
            }
        }
        pub fn apply_resolved(&mut self, resolved: &ElicitationResolved) -> ResolvedOutcome => "Applies `response.elicitation_resolved`." {
            let id = resolved.elicitation_id.as_str();
            let known = self.position(id);
            self.retire(id);
            lut! { known; Some(i) => { self.entries.remove(i); ResolvedOutcome::Retired(resolved.resolution()) }; None => ResolvedOutcome::Unknown; }
        }
        pub fn apply_event(&mut self, event: &ServerStreamEvent) -> Option<DecisionEventOutcome> => "Applies a stream event." {
            lut! { event;
                ServerStreamEvent::ElicitationRequest(r) => Some(DecisionEventOutcome::Request(self.apply_request(r)));
                ServerStreamEvent::ElicitationResolved(r) => Some(DecisionEventOutcome::Resolved(self.apply_resolved(r)));
                _ => None;
            }
        }
        pub fn reconcile(&mut self, snapshot_pending: &[ElicitationRequest]) => "Reconciles with snapshot `pending_elicitations`." {
            let listed = |id: &str| snapshot_pending.iter().any(|r| r.elicitation_id == id);
            let gone: Vec<String> = self.entries.iter().filter(|e| !listed(&e.decision.id)).map(|e| e.decision.id.clone()).collect();
            for id in &gone { self.retire(id); }
            self.entries.retain(|e| listed(&e.decision.id));
            for request in snapshot_pending { self.apply_request(request); }
        }
        /// Validated request answering `decision_id` with `response`.
        /// # Errors
        /// [`DecisionError::ReadOnly`], [`DecisionError::AlreadyResolved`], [`DecisionError::NotFound`], or [`Decision::resolve_request`].
        pub fn prepare_resolve(&self, decision_id: &str, response: &DecisionResponse, read_only: bool) -> Result<ResolveRequest, DecisionError> {
            if read_only { return Err(DecisionError::ReadOnly); }
            pending_or_error(self.entries.iter().find(|e| e.decision.id == decision_id), self.is_retired(decision_id), decision_id)?.decision.resolve_request(response)
        }
        /// Records that the server accepted `response` for `decision_id`.
        /// # Errors
        /// [`DecisionError::AlreadyResolved`] or [`DecisionError::NotFound`].
        pub fn record_answered(&mut self, decision_id: &str, response: DecisionResponse) -> Result<(), DecisionError> {
            let retired = self.is_retired(decision_id);
            pending_or_error(self.entries.iter_mut().find(|e| e.decision.id == decision_id), retired, decision_id)?.state = DecisionState::Answered(response);
            Ok(())
        }
    }
}

fn pending_or_error<E: Borrow<DecisionEntry>>(
    entry: Option<E>,
    retired: bool,
    decision_id: &str,
) -> Result<E, DecisionError> {
    lut! { entry;
        Some(e) if e.borrow().state == DecisionState::Pending => Ok(e);
        Some(_) => Err(DecisionError::AlreadyResolved { decision_id: decision_id.to_owned() });
        None if retired => Err(DecisionError::AlreadyResolved { decision_id: decision_id.to_owned() });
        None => Err(DecisionError::NotFound { decision_id: decision_id.to_owned() });
    }
}
