//! Token scheduling and single-flight refresh, as a pure state machine. Port of
//! `web/ios/Omnigent/DatabricksTokenManager.swift`.
//!
//! The Swift actor did three things at once: decide, perform Keychain I/O, and run the refresh
//! task. Here the core only decides. The host performs every effect the machine asks for and
//! reports the result; time arrives as `now_ms`.
//!
//! # Host contract
//!
//! - Keep one [`TokenManager`] per process and serialize calls into it (an actor or a mutex), so
//!   callers cannot race a rotating refresh token for the same scope.
//! - Perform each [`StoreWrite`] with the shared [`crate::auth::SecureStore`] (`set` with the
//!   bytes, or `delete` when there are none), in the order the machine issued them, then call
//!   [`TokenManager::write_finished`] with the outcome. Writes are idempotent; repeating one is
//!   harmless.
//! - For a [`LookupStep::Load`], `get` the ticket's key and pass the outcome to
//!   [`TokenManager::loaded`]. A missing item is `Ok(None)`; a locked device is an error, never
//!   `Ok(None)`.
//! - For [`LookupStep::StartRefresh`], send the refresh (for example with
//!   [`super::OAuthClient::refresh`]) in a task that **outlives the caller**: a cancelled caller
//!   must not cancel the refresh, because a rotated grant must still be saved. Report the result
//!   with [`TokenManager::refresh_finished`].
//! - Hold each [`WaiterId`] until a [`WaiterCompletion`] for it arrives (from
//!   [`TokenManager::refresh_finished`], [`TokenManager::write_finished`], a mutation, or
//!   [`TokenManager::cancel_waiter`]).
//!
//! A host lookup loop, in outline:
//!
//! ```text
//! step = manager.lookup(scope, mode)
//! loop:
//!   Write(w)        -> manager.write_finished(w.id, store.perform(w)).result?; step = manager.lookup(scope, mode)
//!   Load(t)         -> step = manager.loaded(t, store.get(t.key()), now_ms)?
//!   Ready(tokens)   -> return tokens
//!   StartRefresh{refresh, waiter} -> spawn { manager.refresh_finished(refresh.id, client.refresh(..)) ... }; await waiter
//!   Wait{waiter}    -> await waiter
//! ```

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use super::error::DatabricksError;
use super::issuer::OAuthIssuer;
use super::scope::CredentialScope;
use super::tokens::{DatabricksTokens, decode_record, encode_record};
use crate::auth::{RENEWAL_MARGIN_MS, SecretString, SecureStoreError, SecureStoreKey};

/// A saved bundle is reused only while it has more than this much life left.
pub const REFRESH_MARGIN_MS: u64 = RENEWAL_MARGIN_MS;

/// Whether `tokens` can be used at `now_ms` without refreshing first.
#[must_use]
pub const fn is_usable(tokens: &DatabricksTokens, now_ms: u64) -> bool {
    tokens.expires_at_ms > now_ms.saturating_add(REFRESH_MARGIN_MS)
}

/// How long until `tokens` should be refreshed: zero once inside the safety margin. There are no
/// background timers; a host that wants to refresh proactively can schedule on this.
#[must_use]
pub const fn refresh_due_in_ms(tokens: &DatabricksTokens, now_ms: u64) -> u64 {
    tokens
        .expires_at_ms
        .saturating_sub(REFRESH_MARGIN_MS)
        .saturating_sub(now_ms)
}

/// One caller waiting for a shared refresh.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct WaiterId(u64);

/// One refresh request.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct RefreshId(u64);

/// One store write.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct WriteId(u64);

/// One interactive sign-in; its commit fails once a newer sign-in or a clear supersedes it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SignIn {
    scope: CredentialScope,
    id: u64,
}

impl SignIn {
    /// The scope being signed in to.
    #[must_use]
    pub const fn scope(&self) -> &CredentialScope {
        &self.scope
    }
}

/// What a lookup is for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LookupMode {
    /// Return the saved bundle while it is usable; refresh it otherwise.
    Cached,
    /// The server rejected this (possibly unexpired) access token: refresh it once, but only if
    /// it is still the saved bundle.
    Rejected(DatabricksTokens),
}

/// A secure-store write the host must perform. `Debug` never shows the record bytes.
#[derive(Clone, PartialEq, Eq)]
pub struct StoreWrite {
    /// Report the outcome to [`TokenManager::write_finished`] with this id.
    pub id: WriteId,
    /// The item to write.
    pub key: SecureStoreKey,
    /// The record bytes to `set`, or `None` to `delete` the item.
    pub value: Option<Vec<u8>>,
}

impl fmt::Debug for StoreWrite {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("StoreWrite")
            .field("id", &self.id)
            .field("key", &self.key)
            .field("value", &self.value.as_ref().map(|_| "<redacted record>"))
            .finish()
    }
}

/// A secure-store read the host must perform for a lookup.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LoadTicket {
    scope: CredentialScope,
    mode: LookupMode,
    generation: u64,
}

impl LoadTicket {
    /// The item to read.
    #[must_use]
    pub fn key(&self) -> SecureStoreKey {
        self.scope.store_key()
    }

    /// The scope being looked up.
    #[must_use]
    pub const fn scope(&self) -> &CredentialScope {
        &self.scope
    }
}

/// A refresh the host must send.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RefreshTicket {
    /// Report the outcome to [`TokenManager::refresh_finished`] with this id.
    pub id: RefreshId,
    /// The scope being refreshed.
    pub scope: CredentialScope,
    /// The grant to redeem.
    pub refresh_token: SecretString,
    /// The saved issuer; the refreshed bundle must keep it.
    pub issuer: Option<OAuthIssuer>,
}

/// The next thing a lookup needs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LookupStep {
    /// Persist this earlier change first (a rotation or deletion whose write failed), report it,
    /// then look up again. Saved tokens are never returned while a change is unpersisted.
    Write(StoreWrite),
    /// Read the saved record and pass it to [`TokenManager::loaded`].
    Load(LoadTicket),
    /// The answer: the usable bundle, or `None` when there is no reusable grant (sign-in needed).
    Ready(Option<DatabricksTokens>),
    /// Send `refresh` in a task that outlives this caller, and wait for `waiter`.
    StartRefresh {
        /// The refresh to send.
        refresh: RefreshTicket,
        /// This caller.
        waiter: WaiterId,
    },
    /// Another caller's refresh is running; wait for `waiter`.
    Wait {
        /// This caller.
        waiter: WaiterId,
    },
}

/// The answer for one waiting caller.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WaiterCompletion {
    /// The caller.
    pub waiter: WaiterId,
    /// Its result: the refreshed bundle, `None` when the grant was rejected and cleared, or the
    /// error ([`DatabricksError::Cancelled`] when the caller was cancelled or superseded).
    pub result: Result<Option<DatabricksTokens>, DatabricksError>,
}

/// What a refresh result needs next.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RefreshStep {
    /// Persist the rotation (or the deletion after `invalid_grant`) and report it with
    /// [`TokenManager::write_finished`], which answers the waiters.
    Persist(StoreWrite),
    /// The waiters' answers; nothing to persist (transient failures keep the saved grant).
    Completed(Vec<WaiterCompletion>),
    /// The refresh was superseded by a clear or a newer sign-in; its result is discarded.
    Discarded,
}

/// The outcome of a store write.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WriteOutcome {
    /// Whether the write was durable. A failed write stays pending and is retried before any
    /// lookup can return saved tokens.
    pub result: Result<(), DatabricksError>,
    /// Waiters answered because this write persisted (or failed to persist) a refresh.
    pub completions: Vec<WaiterCompletion>,
}

/// A save or clear: perform `write`, and answer `cancelled` (in-flight refresh waiters).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Mutation {
    /// The write to perform; report it with [`TokenManager::write_finished`].
    pub write: StoreWrite,
    /// Waiters of a refresh this mutation invalidated, all answered with
    /// [`DatabricksError::Cancelled`].
    pub cancelled: Vec<WaiterCompletion>,
}

#[derive(Clone, PartialEq, Eq)]
struct PendingWrite {
    id: WriteId,
    value: Option<Vec<u8>>,
    /// The bundle being saved, for answering refresh waiters.
    tokens: Option<DatabricksTokens>,
    /// The refresh whose result this write persists.
    refresh: Option<RefreshId>,
}

impl fmt::Debug for PendingWrite {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PendingWrite")
            .field("id", &self.id)
            .field("save", &self.value.is_some())
            .field("refresh", &self.refresh)
            .finish_non_exhaustive()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Refresh {
    id: RefreshId,
    saved_issuer: Option<OAuthIssuer>,
    waiters: BTreeSet<WaiterId>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
struct ScopeState {
    generation: u64,
    refresh: Option<Refresh>,
    pending: Option<PendingWrite>,
    sign_in: Option<u64>,
}

/// Per-process token state for every credential scope.
#[derive(Debug, Default)]
pub struct TokenManager {
    scopes: BTreeMap<CredentialScope, ScopeState>,
    next_id: u64,
}

impl TokenManager {
    /// An empty manager. Saved grants live in the host store, so a new manager sees them.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    const fn next(&mut self) -> u64 {
        self.next_id = self.next_id.wrapping_add(1);
        self.next_id
    }

    fn state(&mut self, scope: &CredentialScope) -> &mut ScopeState {
        self.scopes.entry(scope.clone()).or_default()
    }

    /// Starts (or continues) a lookup for `scope`.
    pub fn lookup(&mut self, scope: &CredentialScope, mode: LookupMode) -> LookupStep {
        if let Some(write) = self.pending_write(scope) {
            return LookupStep::Write(write);
        }
        if mode == LookupMode::Cached
            && let Some(waiter) = self.join_refresh(scope)
        {
            return LookupStep::Wait { waiter };
        }
        let generation = self.state(scope).generation;
        LookupStep::Load(LoadTicket {
            scope: scope.clone(),
            mode,
            generation,
        })
    }

    /// Continues a lookup with the store's answer for `ticket`.
    ///
    /// # Errors
    ///
    /// [`DatabricksError::Storage`] when the store failed (never treated as "no credentials"),
    /// [`DatabricksError::InvalidCredentialData`] for a malformed record (left in place), and for
    /// [`LookupMode::Rejected`], [`DatabricksError::CredentialsChanged`] when the saved bundle is
    /// no longer the rejected one (a newer sign-in must not be refreshed on its behalf).
    pub fn loaded(
        &mut self,
        ticket: LoadTicket,
        loaded: Result<Option<Vec<u8>>, SecureStoreError>,
        now_ms: u64,
    ) -> Result<LookupStep, DatabricksError> {
        let bytes = loaded?;
        let LoadTicket {
            scope,
            mode,
            generation,
        } = ticket;
        let state = self.state(&scope);
        if state.generation != generation || state.pending.is_some() {
            // A save or clear landed while the host was reading; plan again from the new state.
            return Ok(self.lookup(&scope, mode));
        }
        let Some(bytes) = bytes else {
            return Ok(LookupStep::Ready(None));
        };
        let saved = decode_record(&bytes)?;
        match mode {
            LookupMode::Cached => {
                if let Some(waiter) = self.join_refresh(&scope) {
                    return Ok(LookupStep::Wait { waiter });
                }
                if is_usable(&saved, now_ms) {
                    return Ok(LookupStep::Ready(Some(saved)));
                }
            }
            LookupMode::Rejected(rejected) => {
                if saved != rejected {
                    return Err(DatabricksError::CredentialsChanged);
                }
                if let Some(waiter) = self.join_refresh(&scope) {
                    return Ok(LookupStep::Wait { waiter });
                }
            }
        }
        Ok(self.start_refresh(&scope, saved))
    }

    fn join_refresh(&mut self, scope: &CredentialScope) -> Option<WaiterId> {
        let waiter = WaiterId(self.next());
        let refresh = self.state(scope).refresh.as_mut()?;
        refresh.waiters.insert(waiter);
        Some(waiter)
    }

    fn start_refresh(&mut self, scope: &CredentialScope, saved: DatabricksTokens) -> LookupStep {
        let id = RefreshId(self.next());
        let waiter = WaiterId(self.next());
        self.state(scope).refresh = Some(Refresh {
            id,
            saved_issuer: saved.issuer.clone(),
            waiters: BTreeSet::from([waiter]),
        });
        LookupStep::StartRefresh {
            refresh: RefreshTicket {
                id,
                scope: scope.clone(),
                refresh_token: saved.refresh_token,
                issuer: saved.issuer,
            },
            waiter,
        }
    }

    /// Applies a refresh result.
    ///
    /// A success must keep the saved issuer (a response that drops it is
    /// [`DatabricksError::InvalidTokenResponse`]) and is persisted before any waiter sees it.
    /// [`DatabricksError::InvalidRefreshGrant`] deletes the grant and answers `None`. Every other
    /// error keeps the saved grant and is passed to the waiters.
    pub fn refresh_finished(
        &mut self,
        refresh: RefreshId,
        result: Result<DatabricksTokens, DatabricksError>,
    ) -> RefreshStep {
        let Some((scope, saved_issuer)) = self.scopes.iter().find_map(|(scope, state)| {
            state
                .refresh
                .as_ref()
                .filter(|current| current.id == refresh && state.pending.is_none())
                .map(|current| (scope.clone(), current.saved_issuer.clone()))
        }) else {
            return RefreshStep::Discarded;
        };
        let result = result.and_then(|tokens| {
            if tokens.issuer == saved_issuer {
                Ok(tokens)
            } else {
                Err(DatabricksError::InvalidTokenResponse)
            }
        });
        let (value, tokens) = match result {
            Ok(tokens) => match encode_record(&tokens) {
                Ok(bytes) => (Some(bytes), Some(tokens)),
                Err(error) => {
                    return RefreshStep::Completed(self.finish_refresh(&scope, &Err(error)));
                }
            },
            Err(DatabricksError::InvalidRefreshGrant) => (None, None),
            Err(error) => return RefreshStep::Completed(self.finish_refresh(&scope, &Err(error))),
        };
        let id = WriteId(self.next());
        self.state(&scope).pending = Some(PendingWrite {
            id,
            value: value.clone(),
            tokens,
            refresh: Some(refresh),
        });
        RefreshStep::Persist(StoreWrite {
            id,
            key: scope.store_key(),
            value,
        })
    }

    fn finish_refresh(
        &mut self,
        scope: &CredentialScope,
        result: &Result<Option<DatabricksTokens>, DatabricksError>,
    ) -> Vec<WaiterCompletion> {
        self.state(scope)
            .refresh
            .take()
            .map(|refresh| {
                refresh
                    .waiters
                    .into_iter()
                    .map(|waiter| WaiterCompletion {
                        waiter,
                        result: result.clone(),
                    })
                    .collect()
            })
            .unwrap_or_default()
    }

    /// Records a store write's outcome.
    pub fn write_finished(
        &mut self,
        write: WriteId,
        result: Result<(), SecureStoreError>,
    ) -> WriteOutcome {
        let result = result.map_err(DatabricksError::Storage);
        let Some((scope, pending)) = self.scopes.iter().find_map(|(scope, state)| {
            state
                .pending
                .as_ref()
                .filter(|pending| pending.id == write)
                .map(|pending| (scope.clone(), pending.clone()))
        }) else {
            // Superseded by a newer write (or already reported): nothing else depends on it.
            return WriteOutcome {
                result,
                completions: Vec::new(),
            };
        };
        if result.is_ok() {
            self.state(&scope).pending = None;
        }
        let completions = match pending.refresh {
            Some(refresh)
                if self
                    .state(&scope)
                    .refresh
                    .as_ref()
                    .is_some_and(|current| current.id == refresh) =>
            {
                // On failure the rotation stays pending in memory: the consumed grant is never
                // reused, and the next lookup retries persistence first.
                let answer = result.clone().map(|()| pending.tokens);
                self.finish_refresh(&scope, &answer)
            }
            _ => Vec::new(),
        };
        WriteOutcome {
            result,
            completions,
        }
    }

    /// Cancels one waiter. The refresh keeps running for the others (and is still persisted
    /// when no waiter remains). `None` when the waiter was already answered.
    pub fn cancel_waiter(&mut self, waiter: WaiterId) -> Option<WaiterCompletion> {
        self.scopes
            .values_mut()
            .filter_map(|state| state.refresh.as_mut())
            .any(|refresh| refresh.waiters.remove(&waiter))
            .then_some(WaiterCompletion {
                waiter,
                result: Err(DatabricksError::Cancelled),
            })
    }

    /// Starts an interactive sign-in for `scope`. A newer sign-in or a clear makes this one's
    /// commit fail.
    pub fn begin_sign_in(&mut self, scope: &CredentialScope) -> SignIn {
        let id = self.next();
        self.state(scope).sign_in = Some(id);
        SignIn {
            scope: scope.clone(),
            id,
        }
    }

    /// Ends a sign-in that will not commit (failed or cancelled).
    pub fn end_sign_in(&mut self, sign_in: &SignIn) {
        let state = self.state(&sign_in.scope);
        if state.sign_in == Some(sign_in.id) {
            state.sign_in = None;
        }
    }

    /// Commits a sign-in's tokens.
    ///
    /// # Errors
    ///
    /// [`DatabricksError::Cancelled`] when a newer sign-in or a clear superseded `sign_in`;
    /// otherwise see [`TokenManager::save`].
    pub fn save_signed_in(
        &mut self,
        sign_in: &SignIn,
        tokens: &DatabricksTokens,
    ) -> Result<Mutation, DatabricksError> {
        if self.state(&sign_in.scope).sign_in != Some(sign_in.id) {
            return Err(DatabricksError::Cancelled);
        }
        self.save(&sign_in.scope, tokens)
    }

    /// Replaces the saved bundle for `scope`. Any in-flight refresh is invalidated, so its late
    /// result can never overwrite this bundle.
    ///
    /// # Errors
    ///
    /// [`DatabricksError::InvalidCredentialData`] for invalid tokens, which are never persisted.
    pub fn save(
        &mut self,
        scope: &CredentialScope,
        tokens: &DatabricksTokens,
    ) -> Result<Mutation, DatabricksError> {
        let bytes = encode_record(tokens)?;
        Ok(self.mutate(scope, Some(bytes), Some(tokens.clone())))
    }

    /// Deletes the saved bundle for `scope`, invalidating any in-flight refresh and sign-in.
    pub fn clear(&mut self, scope: &CredentialScope) -> Mutation {
        self.mutate(scope, None, None)
    }

    fn mutate(
        &mut self,
        scope: &CredentialScope,
        value: Option<Vec<u8>>,
        tokens: Option<DatabricksTokens>,
    ) -> Mutation {
        let id = WriteId(self.next());
        let state = self.state(scope);
        state.sign_in = None;
        state.generation = state.generation.wrapping_add(1);
        let cancelled = state
            .refresh
            .take()
            .map(|refresh| {
                refresh
                    .waiters
                    .into_iter()
                    .map(|waiter| WaiterCompletion {
                        waiter,
                        result: Err(DatabricksError::Cancelled),
                    })
                    .collect()
            })
            .unwrap_or_default();
        state.pending = Some(PendingWrite {
            id,
            value: value.clone(),
            tokens,
            refresh: None,
        });
        Mutation {
            write: StoreWrite {
                id,
                key: scope.store_key(),
                value,
            },
            cancelled,
        }
    }

    /// Whether `candidate` is still the durable bundle for `scope`, given the host's fresh read
    /// of the store. Always false while a change is unpersisted.
    ///
    /// # Errors
    ///
    /// [`DatabricksError::Storage`] when the read failed, or
    /// [`DatabricksError::InvalidCredentialData`] for a malformed record.
    pub fn is_current(
        &self,
        scope: &CredentialScope,
        stored: Result<Option<Vec<u8>>, SecureStoreError>,
        candidate: &DatabricksTokens,
    ) -> Result<bool, DatabricksError> {
        let stored = stored?;
        if self
            .scopes
            .get(scope)
            .is_some_and(|state| state.pending.is_some())
        {
            return Ok(false);
        }
        match stored {
            None => Ok(false),
            Some(bytes) => Ok(&decode_record(&bytes)? == candidate),
        }
    }

    /// The write a lookup must flush first, if any.
    fn pending_write(&self, scope: &CredentialScope) -> Option<StoreWrite> {
        let pending = self.scopes.get(scope)?.pending.as_ref()?;
        Some(StoreWrite {
            id: pending.id,
            key: scope.store_key(),
            value: pending.value.clone(),
        })
    }
}

/// A debug-build fault for manual recovery testing against a real workspace.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CredentialFault {
    /// Replace the access token and expire it: expect a silent refresh.
    ClearedAccessToken,
    /// Replace the access token but keep it unexpired: expect one server rejection, then one
    /// refresh and retry.
    RejectedAccessToken,
    /// Replace both tokens and expire them: expect a sign-in prompt, not a silent retry.
    ClearedRefreshToken,
}

/// The value fault injection writes in place of a real token.
pub const DEBUG_CLEARED_TOKEN: &str = "debug-cleared-by-tester";

impl CredentialFault {
    /// `saved` with only this fault's fields changed. Save the result with
    /// [`TokenManager::save`].
    #[must_use]
    pub fn apply(self, saved: &DatabricksTokens, now_ms: u64) -> DatabricksTokens {
        let cleared = SecretString::new(DEBUG_CLEARED_TOKEN);
        match self {
            Self::ClearedAccessToken => DatabricksTokens {
                access_token: cleared,
                expires_at_ms: 0,
                ..saved.clone()
            },
            Self::RejectedAccessToken => DatabricksTokens {
                access_token: cleared,
                expires_at_ms: saved.expires_at_ms.max(now_ms.saturating_add(600_000)),
                ..saved.clone()
            },
            Self::ClearedRefreshToken => DatabricksTokens {
                access_token: cleared.clone(),
                refresh_token: cleared,
                expires_at_ms: 0,
                ..saved.clone()
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::databricks::test_support::{
        ACCOUNT_ISSUER, TokenHarness, scope, scope_for_client, tokens,
    };
    use crate::auth::testing::{AZURE_WORKSPACE_DOMAIN, WORKSPACE_DOMAIN};

    const NOW: u64 = 1_000_000;

    fn default_scope() -> CredentialScope {
        scope(&format!("https://dbc-123.cloud.{WORKSPACE_DOMAIN}"))
    }

    #[test]
    fn lookup_margin_waiters_and_scope_isolation() {
        let mut h = TokenHarness::new(NOW);
        let sc = default_scope();
        assert_eq!(h.tokens(&sc), Ok(None));
        let valid = tokens("test-access", "test-refresh", 3_000_000, None);
        h.save(&sc, &valid).unwrap();
        let mut restored = h.with_new_manager();
        assert_eq!(restored.tokens(&sc), Ok(Some(valid)));
        assert_eq!(restored.refreshes, []);

        let mut hm = TokenHarness::new(NOW);
        hm.put(&sc, &tokens("a", "r", NOW + 60_000, None));
        let rot = tokens("next", "nr", 3_000_000, None);
        hm.auto_refresh = Some(Ok(rot.clone()));
        assert_eq!(hm.tokens(&sc), Ok(Some(rot.clone())));
        assert_eq!(hm.stored(&sc), Some(rot));
        let fresh = tokens("a", "r", NOW + 60_001, None);
        assert_eq!(
            (
                refresh_due_in_ms(&fresh, NOW),
                refresh_due_in_ms(&fresh, NOW + 5)
            ),
            (1, 0)
        );

        let mut cw = TokenHarness::new(NOW);
        let sb = scope(&format!("https://adb-123.{AZURE_WORKSPACE_DOMAIN}"));
        cw.put(&sc, &tokens("a", "r-a", 900_000, None));
        cw.put(&sb, &tokens("a", "r-b", 900_000, None));
        let (w1, w2, wo) = (cw.begin(&sc), cw.begin(&sc), cw.begin(&sb));
        assert_eq!(cw.refreshes.len(), 2);
        let c1 = cw.manager.cancel_waiter(w1).map(|c| c.result);
        assert_eq!(c1, Some(Err(DatabricksError::Cancelled)));
        let ra = tokens("na", "ra", NOW + 3_600_000, None);
        let rb = tokens("nb", "rb", NOW + 3_600_000, None);
        cw.finish_refresh(0, Ok(ra.clone()));
        cw.finish_refresh(1, Ok(rb.clone()));
        assert_eq!(cw.result(w2), Some(Ok(Some(ra.clone()))));
        assert_eq!(cw.result(wo), Some(Ok(Some(rb))));
        assert_eq!(cw.stored(&sc), Some(ra));

        let mut ac = TokenHarness::new(NOW);
        ac.put(&sc, &tokens("a", "r", 900_000, None));
        let w = ac.begin(&sc);
        assert!(ac.manager.cancel_waiter(w).is_some());
        let p = tokens("p", "pr", 3_000_000, None);
        ac.finish_refresh(0, Ok(p.clone()));
        assert_eq!(ac.stored(&sc), Some(p));
    }

    #[test]
    fn errors_write_retries_and_clear_semantics() {
        use DatabricksError as E;

        let mut h = TokenHarness::new(NOW);
        let sc = default_scope();
        let u = format!("https://dbc-123.cloud.{WORKSPACE_DOMAIN}");
        let other = scope_for_client(&u, "other-client");
        let iss = OAuthIssuer::parse(ACCOUNT_ISSUER).unwrap();
        let saved = tokens("a", "r", 900_000, Some(iss));
        h.put(&sc, &saved);
        h.put(&other, &saved);

        h.auto_refresh = Some(Err(E::TokenExchangeFailed { status: 503 }));
        assert_eq!(h.tokens(&sc), Err(E::TokenExchangeFailed { status: 503 }));
        h.auto_refresh = Some(Ok(tokens("a", "r", 3_000_000, None)));
        assert_eq!(h.tokens(&sc), Err(E::InvalidTokenResponse));
        assert_eq!(h.stored(&sc), Some(saved.clone()));

        h.auto_refresh = Some(Err(E::InvalidRefreshGrant));
        assert_eq!(h.tokens(&sc), Ok(None));
        assert_eq!(h.stored(&sc), None);
        assert_eq!(h.stored(&other), Some(saved.clone()));
        h.store.fail_get.set(true);
        assert!(matches!(h.tokens(&sc), Err(E::Storage(_))));
        h.store.fail_get.set(false);
        h.store.insert(&sc.store_key(), b"not-json");
        assert_eq!(h.tokens(&sc), Err(E::InvalidCredentialData));

        let mut wr = TokenHarness::new(NOW);
        let rot = tokens("rot-a", "rot-r", 3_000_000, saved.issuer.clone());
        wr.put(&sc, &saved);
        wr.store.fail_set.set(true);
        wr.auto_refresh = Some(Ok(rot.clone()));
        assert!(matches!(wr.tokens(&sc), Err(E::Storage(_))));
        wr.store.fail_set.set(false);
        assert_eq!(wr.tokens(&sc), Ok(Some(rot.clone())));
        assert_eq!(wr.refreshes.len(), 1);
        assert_eq!(wr.stored(&sc), Some(rot));

        wr.store.fail_delete.set(true);
        assert!(matches!(wr.clear(&sc), Err(E::Storage(_))));
        wr.store.fail_delete.set(false);
        assert_eq!((wr.tokens(&sc), wr.stored(&sc)), (Ok(None), None));
    }

    #[test]
    fn races_stale_rejected_tokens_pending_write_and_faults() {
        use DatabricksError as E;

        let sc = default_scope();
        for replace in [false, true] {
            let mut h = TokenHarness::new(NOW);
            h.put(&sc, &tokens("a", "r", 900_000, None));
            let w = h.begin(&sc);
            let newer = tokens("new", "nr", 3_000_000, None);
            if replace {
                let si = h.manager.begin_sign_in(&sc);
                h.save_signed_in(&si, &newer).unwrap();
            } else {
                h.clear(&sc).unwrap();
            }
            assert_eq!(h.result(w), Some(Err(E::Cancelled)));
            h.finish_refresh(0, Ok(tokens("stale", "sr", 3_000_000, None)));
            assert_eq!(h.stored(&sc), replace.then_some(newer));
        }

        let mut h = TokenHarness::new(NOW);
        let cur = tokens("cur", "r", 3_000_000, None);
        let rot = tokens("rot", "r2", 3_000_000, None);
        h.put(&sc, &cur);
        let old = tokens("old", "r", 3_000_000, None);
        assert_eq!(h.refresh_rejected(&sc, &old), Err(E::CredentialsChanged));
        h.auto_refresh = Some(Ok(rot.clone()));
        assert_eq!(h.refresh_rejected(&sc, &cur), Ok(Some(rot)));

        let mut mgr = TokenManager::new();
        let LookupStep::Load(ticket) = mgr.lookup(&sc, LookupMode::Cached) else {
            panic!("load")
        };
        let newer = tokens("newer", "r", 3_000_000, None);
        let muta = mgr.save(&sc, &newer).unwrap();
        assert_eq!(
            mgr.loaded(ticket, Ok(None), NOW).unwrap(),
            LookupStep::Write(muta.write.clone())
        );
        assert!(!format!("{:?}", muta.write).contains("newer"));
        let enc = encode_record(&newer).unwrap();
        assert_eq!(mgr.is_current(&sc, Ok(Some(enc)), &newer), Ok(false));

        let clr = CredentialFault::ClearedAccessToken.apply(&newer, NOW);
        assert!(!is_usable(&clr, NOW) && clr.refresh_token == newer.refresh_token);
        let r_fault = CredentialFault::ClearedRefreshToken.apply(&newer, NOW);
        assert_eq!(
            decode_record(&encode_record(&r_fault).unwrap()).unwrap(),
            r_fault
        );
    }
}
