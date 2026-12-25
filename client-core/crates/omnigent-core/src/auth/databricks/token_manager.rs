//! Token scheduling and single-flight refresh, as a pure state machine.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use super::error::DatabricksError;
use super::issuer::OAuthIssuer;
use super::scope::CredentialScope;
use super::tokens::{DatabricksTokens, decode_record, encode_record};
use crate::auth::{RENEWAL_MARGIN_MS, SecretString, SecureStoreError, SecureStoreKey};
use crate::macros::{pub_enums, pub_structs};

/// A saved bundle is reused only while it has more than this much life left.
pub const REFRESH_MARGIN_MS: u64 = RENEWAL_MARGIN_MS;

/// Whether `tokens` can be used at `now_ms` without refreshing first.
#[must_use]
pub const fn is_usable(tokens: &DatabricksTokens, now_ms: u64) -> bool {
    tokens.expires_at_ms > now_ms.saturating_add(REFRESH_MARGIN_MS)
}

/// How long until `tokens` should be refreshed: zero once inside the safety margin.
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

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum LookupMode => "What a lookup is for." {
        Cached => "Return the saved bundle while it is usable; refresh it otherwise.",
        Rejected(DatabricksTokens) => "The server rejected this (possibly unexpired) access token: refresh it once, but only if it is still the saved bundle.",
    }
}

pub_structs! {
    #[derive(Clone, PartialEq, Eq)] pub struct StoreWrite => "A secure-store write the host must perform. `Debug` never shows the record bytes." {
        pub id: WriteId => "Report the outcome to [`TokenManager::write_finished`] with this id.",
        pub key: SecureStoreKey => "The item to write.",
        pub value: Option<Vec<u8>> => "The record bytes to `set`, or `None` to `delete` the item.",
    }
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

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct RefreshTicket => "A refresh the host must send." {
        pub id: RefreshId => "Report the outcome to [`TokenManager::refresh_finished`] with this id.",
        pub scope: CredentialScope => "The scope being refreshed.",
        pub refresh_token: SecretString => "The grant to redeem.",
        pub issuer: Option<OAuthIssuer> => "The saved issuer; the refreshed bundle must keep it.",
    }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum LookupStep => "The next thing a lookup needs." {
        Write(StoreWrite) => "Persist this earlier change first (a rotation or deletion whose write failed), report it, then look up again.",
        Load(LoadTicket) => "Read the saved record and pass it to [`TokenManager::loaded`].",
        Ready(Option<DatabricksTokens>) => "The answer: the usable bundle, or `None` when there is no reusable grant (sign-in needed).",
        StartRefresh { refresh: RefreshTicket => "The refresh to send.", waiter: WaiterId => "This caller.", } => "Send `refresh` in a task that outlives this caller, and wait for `waiter`.",
        Wait { waiter: WaiterId => "This caller." } => "Another caller's refresh is running; wait for `waiter`.",
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct WaiterCompletion => "The answer for one waiting caller." {
        pub waiter: WaiterId => "The caller.",
        pub result: Result<Option<DatabricksTokens>, DatabricksError> => "Its result: the refreshed bundle, `None` when the grant was rejected and cleared, or the error ([`DatabricksError::Cancelled`] when the caller was cancelled or superseded).",
    }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum RefreshStep => "What a refresh result needs next." {
        Persist(StoreWrite) => "Persist the rotation (or the deletion after `invalid_grant`) and report it with [`TokenManager::write_finished`], which answers the waiters.",
        Completed(Vec<WaiterCompletion>) => "The waiters' answers; nothing to persist (transient failures keep the saved grant).",
        Discarded => "The refresh was superseded by a clear or a newer sign-in; its result is discarded.",
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct WriteOutcome => "The outcome of a store write." {
        pub result: Result<(), DatabricksError> => "Whether the write was durable.",
        pub completions: Vec<WaiterCompletion> => "Waiters answered because this write persisted (or failed to persist) a refresh.",
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct Mutation => "A save or clear: perform `write`, and answer `cancelled` (in-flight refresh waiters)." {
        pub write: StoreWrite => "The write to perform; report it with [`TokenManager::write_finished`].",
        pub cancelled: Vec<WaiterCompletion> => "Waiters of a refresh this mutation invalidated, all answered with [`DatabricksError::Cancelled`].",
    }
}

#[derive(Clone, PartialEq, Eq)]
struct PendingWrite {
    id: WriteId,
    value: Option<Vec<u8>>,
    tokens: Option<DatabricksTokens>,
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
    /// # Errors
    /// [`DatabricksError::Storage`] when the store failed (never treated as "no credentials"), [`DatabricksError::InvalidCredentialData`] for a malformed record (left in place), and for [`LookupMode::Rejected`], [`DatabricksError::CredentialsChanged`] when the saved bundle is no longer the rejected one (a newer sign-in must not be refreshed on its behalf).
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

    /// Cancels one waiter.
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

    /// Starts an interactive sign-in for `scope`.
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
    /// # Errors
    /// [`DatabricksError::Cancelled`] when a newer sign-in or a clear superseded `sign_in`; otherwise see [`TokenManager::save`].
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

    /// Replaces the saved bundle for `scope`.
    /// # Errors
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

    /// Whether `candidate` is still the durable bundle for `scope`, given the host's fresh read of the store.
    /// # Errors
    /// [`DatabricksError::Storage`] when the read failed, or [`DatabricksError::InvalidCredentialData`] for a malformed record.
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

    fn pending_write(&self, scope: &CredentialScope) -> Option<StoreWrite> {
        let pending = self.scopes.get(scope)?.pending.as_ref()?;
        Some(StoreWrite {
            id: pending.id,
            key: scope.store_key(),
            value: pending.value.clone(),
        })
    }
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum CredentialFault => "A debug-build fault for manual recovery testing against a real workspace." {
        ClearedAccessToken => "Replace the access token and expire it: expect a silent refresh.",
        RejectedAccessToken => "Replace the access token but keep it unexpired: expect one server rejection, then one refresh and retry.",
        ClearedRefreshToken => "Replace both tokens and expire them: expect a sign-in prompt, not a silent retry.",
    }
}

/// The value fault injection writes in place of a real token.
pub const DEBUG_CLEARED_TOKEN: &str = "debug-cleared-by-tester";

impl CredentialFault {
    /// `saved` with only this fault's fields changed.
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
    use crate::testing::{chk, eqs};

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
        let mut hm = TokenHarness::new(NOW);
        hm.put(&sc, &tokens("a", "r", NOW + 60_000, None));
        let rot = tokens("next", "nr", 3_000_000, None);
        hm.auto_refresh = Some(Ok(rot.clone()));
        let fresh = tokens("a", "r", NOW + 60_001, None);
        let mut cw = TokenHarness::new(NOW);
        let sb = scope(&format!("https://adb-123.{AZURE_WORKSPACE_DOMAIN}"));
        cw.put(&sc, &tokens("a", "r-a", 900_000, None));
        cw.put(&sb, &tokens("a", "r-b", 900_000, None));
        let (w1, w2, wo) = (cw.begin(&sc), cw.begin(&sc), cw.begin(&sb));
        let c1 = cw.manager.cancel_waiter(w1).map(|c| c.result);
        let (ra, rb) = (
            tokens("na", "ra", NOW + 3_600_000, None),
            tokens("nb", "rb", NOW + 3_600_000, None),
        );
        cw.finish_refresh(0, Ok(ra.clone()));
        cw.finish_refresh(1, Ok(rb.clone()));
        let mut ac = TokenHarness::new(NOW);
        ac.put(&sc, &tokens("a", "r", 900_000, None));
        let w = ac.begin(&sc);
        assert!(ac.manager.cancel_waiter(w).is_some());
        let p = tokens("p", "pr", 3_000_000, None);
        ac.finish_refresh(0, Ok(p.clone()));
        eqs! {
            (restored.tokens(&sc), restored.refreshes.is_empty()) => (Ok(Some(valid)), true);
            (hm.tokens(&sc), hm.stored(&sc)) => (Ok(Some(rot.clone())), Some(rot));
            (refresh_due_in_ms(&fresh, NOW), refresh_due_in_ms(&fresh, NOW + 5)) => (1, 0);
            (cw.refreshes.len(), c1) => (2, Some(Err(DatabricksError::Cancelled)));
            (cw.result(w2), cw.result(wo), cw.stored(&sc)) => (Some(Ok(Some(ra.clone()))), Some(Ok(Some(rb))), Some(ra));
            ac.stored(&sc) => Some(p);
        }
    }

    #[test]
    fn errors_and_storage_retries() {
        use DatabricksError as E;
        let (mut h, sc) = (TokenHarness::new(NOW), default_scope());
        let other = scope_for_client(
            &format!("https://dbc-123.cloud.{WORKSPACE_DOMAIN}"),
            "other-client",
        );
        let saved = tokens(
            "a",
            "r",
            900_000,
            Some(OAuthIssuer::parse(ACCOUNT_ISSUER).unwrap()),
        );
        h.put(&sc, &saved);
        h.put(&other, &saved);
        h.auto_refresh = Some(Err(E::TokenExchangeFailed { status: 503 }));
        let e503 = h.tokens(&sc);
        h.auto_refresh = Some(Ok(tokens("a", "r", 3_000_000, None)));
        let einv = h.tokens(&sc);
        let kept = h.stored(&sc);
        h.auto_refresh = Some(Err(E::InvalidRefreshGrant));
        let cleared = h.tokens(&sc);
        let (gone, other_kept) = (h.stored(&sc), h.stored(&other));
        h.store.fail_get.set(true);
        let fail_get = h.tokens(&sc);
        h.store.fail_get.set(false);
        h.store.insert(&sc.store_key(), b"not-json");
        let mut wr = TokenHarness::new(NOW);
        let rot = tokens("rot-a", "rot-r", 3_000_000, saved.issuer.clone());
        wr.put(&sc, &saved);
        wr.store.fail_set.set(true);
        wr.auto_refresh = Some(Ok(rot.clone()));
        let fail_set = wr.tokens(&sc);
        wr.store.fail_set.set(false);
        let retried = wr.tokens(&sc);
        let (ref_cnt, stored_rot) = (wr.refreshes.len(), wr.stored(&sc));
        wr.store.fail_delete.set(true);
        let fail_del = wr.clear(&sc);
        wr.store.fail_delete.set(false);
        eqs! {
            (e503, einv, kept) => (Err(E::TokenExchangeFailed { status: 503 }), Err(E::InvalidTokenResponse), Some(saved.clone()));
            (cleared, gone, other_kept, h.tokens(&sc)) => (Ok(None), None, Some(saved), Err(E::InvalidCredentialData));
            (retried, ref_cnt, stored_rot) => (Ok(Some(rot.clone())), 1, Some(rot));
            (wr.tokens(&sc), wr.stored(&sc)) => (Ok(None), None);
        }
        chk! { fail_get => Err(E::Storage(_)); fail_set => Err(E::Storage(_)); fail_del => Err(E::Storage(_)); }
    }

    #[test]
    fn races_rejections_and_faults() {
        use DatabricksError as E;
        let sc = default_scope();
        for replace in [false, true] {
            let mut rh = TokenHarness::new(NOW);
            rh.put(&sc, &tokens("a", "r", 900_000, None));
            let w = rh.begin(&sc);
            let newer = tokens("new", "nr", 3_000_000, None);
            if replace {
                let si = rh.manager.begin_sign_in(&sc);
                rh.save_signed_in(&si, &newer).unwrap();
            } else {
                rh.clear(&sc).unwrap();
            }
            assert_eq!(rh.result(w), Some(Err(E::Cancelled)));
            rh.finish_refresh(0, Ok(tokens("stale", "sr", 3_000_000, None)));
            assert_eq!(rh.stored(&sc), replace.then_some(newer));
        }
        let mut rej = TokenHarness::new(NOW);
        let (cur, rot2) = (
            tokens("cur", "r", 3_000_000, None),
            tokens("rot", "r2", 3_000_000, None),
        );
        rej.put(&sc, &cur);
        let old_err = rej.refresh_rejected(&sc, &tokens("old", "r", 3_000_000, None));
        rej.auto_refresh = Some(Ok(rot2.clone()));
        let mut mgr = TokenManager::new();
        let LookupStep::Load(ticket) = mgr.lookup(&sc, LookupMode::Cached) else {
            panic!("load")
        };
        let newer = tokens("newer", "r", 3_000_000, None);
        let muta = mgr.save(&sc, &newer).unwrap();
        let enc = encode_record(&newer).unwrap();
        let clr = CredentialFault::ClearedAccessToken.apply(&newer, NOW);
        let r_fault = CredentialFault::ClearedRefreshToken.apply(&newer, NOW);
        assert!(
            !format!("{:?}", muta.write).contains("newer")
                && !is_usable(&clr, NOW)
                && clr.refresh_token == newer.refresh_token
        );
        eqs! {
            (old_err, rej.refresh_rejected(&sc, &cur)) => (Err(E::CredentialsChanged), Ok(Some(rot2)));
            mgr.loaded(ticket, Ok(None), NOW).unwrap() => LookupStep::Write(muta.write);
            mgr.is_current(&sc, Ok(Some(enc)), &newer) => Ok(false);
            decode_record(&encode_record(&r_fault).unwrap()).unwrap() => r_fault;
        }
    }
}
