//! Submission ledger for sends whose outcome is uncertain.

use crate::macros::{pub_enums, pub_structs};
use std::collections::{BTreeMap, BTreeSet};

/// Identifies one [`SubmissionOperation`]. Ids are unique within one ledger.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct OperationId(u64);

impl OperationId {
    /// The raw id, for logging and FFI mirrors.
    #[must_use]
    pub const fn get(self) -> u64 {
        self.0
    }
}

pub_structs! {
    /// One send the ledger has admitted. Only [`SubmissionLedger::begin`] creates these.
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SubmissionOperation { id: OperationId, scope: String, session_id: String, draft: String }
}

impl SubmissionOperation {
    /// The operation's id.
    #[must_use]
    pub const fn id(&self) -> OperationId {
        self.id
    }

    /// Delivery scope (server plus account) the send belongs to.
    #[must_use]
    pub fn scope(&self) -> &str {
        &self.scope
    }

    /// Session the send targets.
    #[must_use]
    pub fn session_id(&self) -> &str {
        &self.session_id
    }

    /// The draft text as it was when the send began.
    #[must_use]
    pub fn draft(&self) -> &str {
        &self.draft
    }
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum SubmissionOutcome { Accepted, Rejected, Uncertain }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum LedgerError {
        #[error("a message to session {session_id} is already being sent")] SendInFlight { session_id: String },
        #[error("the last message to session {session_id} may already have been delivered; review it before sending again")] DeliveryUncertain { session_id: String },
        #[error("operation {} is not the send in flight", operation.get())] StaleOperation { operation: OperationId },
        #[error("submission ledger operation ids are exhausted")] IdsExhausted,
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SubmissionResolution { pub draft: String, pub is_uncertain: bool }
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
struct Key {
    scope: String,
    session_id: String,
}

impl Key {
    fn new(scope: &str, session_id: &str) -> Self {
        Self {
            scope: scope.to_owned(),
            session_id: session_id.to_owned(),
        }
    }
}

/// Delivery state for message sends, keyed by scope and session.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SubmissionLedger {
    next_id: u64,
    pending: BTreeMap<Key, SubmissionOperation>,
    uncertain: BTreeSet<Key>,
}

impl SubmissionLedger {
    /// An empty ledger.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// Admits a send of `draft` to `session_id` in `scope`.
    /// # Errors
    /// [`LedgerError::SendInFlight`] or [`LedgerError::DeliveryUncertain`] when the session is blocked; [`LedgerError::IdsExhausted`] if no id is left.
    pub fn begin(
        &mut self,
        scope: &str,
        session_id: &str,
        draft: &str,
    ) -> Result<SubmissionOperation, LedgerError> {
        let key = Key::new(scope, session_id);
        if self.pending.contains_key(&key) {
            return Err(LedgerError::SendInFlight {
                session_id: session_id.to_owned(),
            });
        }
        if self.uncertain.contains(&key) {
            return Err(LedgerError::DeliveryUncertain {
                session_id: session_id.to_owned(),
            });
        }
        let id = OperationId(self.next_id);
        self.next_id = self
            .next_id
            .checked_add(1)
            .ok_or(LedgerError::IdsExhausted)?;
        let operation = SubmissionOperation {
            id,
            scope: key.scope.clone(),
            session_id: key.session_id.clone(),
            draft: draft.to_owned(),
        };
        self.pending.insert(key, operation.clone());
        Ok(operation)
    }

    /// Records how `operation` ended.
    /// # Errors
    /// [`LedgerError::StaleOperation`] when `operation` is not the send in flight for its session (an old or duplicate completion).
    pub fn complete(
        &mut self,
        operation: &SubmissionOperation,
        outcome: SubmissionOutcome,
        current_draft: &str,
    ) -> Result<SubmissionResolution, LedgerError> {
        let key = Key::new(&operation.scope, &operation.session_id);
        if self.pending.get(&key) != Some(operation) {
            return Err(LedgerError::StaleOperation {
                operation: operation.id,
            });
        }
        self.pending.remove(&key);
        if outcome == SubmissionOutcome::Uncertain {
            self.uncertain.insert(key.clone());
        }
        let draft = if outcome == SubmissionOutcome::Accepted && current_draft == operation.draft {
            String::new()
        } else {
            current_draft.to_owned()
        };
        Ok(SubmissionResolution {
            draft,
            is_uncertain: self.uncertain.contains(&key),
        })
    }

    /// Sessions in `scope` with a send in flight.
    #[must_use]
    pub fn pending_session_ids(&self, scope: &str) -> BTreeSet<String> {
        self.pending
            .keys()
            .filter(|key| key.scope == scope)
            .map(|key| key.session_id.clone())
            .collect()
    }

    /// Sessions in `scope` blocked by an unreviewed uncertain send.
    #[must_use]
    pub fn uncertain_session_ids(&self, scope: &str) -> BTreeSet<String> {
        self.uncertain
            .iter()
            .filter(|key| key.scope == scope)
            .map(|key| key.session_id.clone())
            .collect()
    }

    /// Whether [`Self::begin`] would refuse a send to `session_id` in `scope`.
    #[must_use]
    pub fn is_blocked(&self, scope: &str, session_id: &str) -> bool {
        let key = Key::new(scope, session_id);
        self.pending.contains_key(&key) || self.uncertain.contains(&key)
    }

    /// Records that the user has reviewed the uncertain send to `session_id` in `scope`, which unblocks it.
    pub fn acknowledge_uncertainty(&mut self, scope: &str, session_id: &str) -> bool {
        self.uncertain.remove(&Key::new(scope, session_id))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, chk, eqs};
    const SCOPE: &str = "http://127.0.0.1:6767|local";
    const OTHER: &str = "http://127.0.0.1:7777|other";

    #[test]
    fn ledger_enforces_inflight_stale_uncertain_and_scope_isolation() {
        use {LedgerError as E, SubmissionOutcome as O};
        let mut l = SubmissionLedger::new();
        let first = l.begin(SCOPE, "s", "Hello").unwrap();
        assert!(l.is_blocked(SCOPE, "s"));
        assert_eq!(l.pending_session_ids(OTHER), BTreeSet::new());
        chk! { l.begin(SCOPE, "s", "Dup") => Err(E::SendInFlight { .. }); }
        let ok = l.complete(&first, O::Accepted, "Hello").unwrap();
        let edited = l.begin(SCOPE, "s", "Hello").unwrap();
        chk! { l.complete(&first, O::Uncertain, "X") => Err(E::StaleOperation { .. }); }
        eqs! {
            (ok.draft.as_str(), ok.is_uncertain) => ("", false);
            l.complete(&edited, O::Accepted, "New").unwrap().draft.as_str() => "New";
        }
        let rej = l.begin(SCOPE, "s", "R").unwrap();
        assert_eq!(l.complete(&rej, O::Rejected, "R").unwrap().draft, "R");
        assert!(!l.is_blocked(SCOPE, "s"));
        let (op, other) = (
            l.begin(SCOPE, "s", "U").unwrap(),
            l.begin(OTHER, "s", "O").unwrap(),
        );
        asserts! { l.complete(&op, O::Uncertain, "U").unwrap().is_uncertain; l.uncertain_session_ids(OTHER).is_empty(); l.complete(&other, O::Accepted, "O").unwrap().draft.is_empty(); }
        chk! { l.begin(SCOPE, "s", "X") => Err(E::DeliveryUncertain { .. }); }
        asserts! { !l.acknowledge_uncertainty(OTHER, "s"); l.acknowledge_uncertainty(SCOPE, "s"); l.begin(SCOPE, "s", "Retry").is_ok(); }
    }
}
