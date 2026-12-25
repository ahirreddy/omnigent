//! Token scheduling and single-flight refresh, as a pure state machine.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use super::error::DatabricksError;
use super::issuer::OAuthIssuer;
use super::scope::CredentialScope;
use super::tokens::{DatabricksTokens, decode_record, encode_record};
use crate::auth::{RENEWAL_MARGIN_MS, SecretString, SecureStoreError, SecureStoreKey};
use crate::macros::{build, lut, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    pub const REFRESH_MARGIN_MS: u64 = RENEWAL_MARGIN_MS => "A saved bundle is reused only while it has more than this much life left.";
    pub const DEBUG_CLEARED_TOKEN: &str = "debug-cleared-by-tester" => "The value fault injection writes in place of a real token.";
}

methods! {
    #[must_use] pub const fn is_usable(tokens: &DatabricksTokens, now_ms: u64) -> bool => "Whether `tokens` can be used at `now_ms` without refreshing first." {
        tokens.expires_at_ms > now_ms.saturating_add(REFRESH_MARGIN_MS)
    }
    #[must_use] pub const fn refresh_due_in_ms(tokens: &DatabricksTokens, now_ms: u64) -> u64 => "How long until `tokens` should be refreshed; zero inside the safety margin." {
        tokens.expires_at_ms.saturating_sub(REFRESH_MARGIN_MS).saturating_sub(now_ms)
    }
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

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SignIn => "One interactive sign-in; its commit fails once superseded." { scope: CredentialScope, id: u64 }
    #[derive(Clone, PartialEq, Eq)] pub struct StoreWrite => "A secure-store write the host must perform. `Debug` redacts record bytes." {
        pub id: WriteId, pub key: SecureStoreKey, pub value: Option<Vec<u8>>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct LoadTicket => "A secure-store read the host must perform for a lookup." {
        scope: CredentialScope, mode: LookupMode, generation: u64,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct RefreshTicket => "A refresh the host must send." {
        pub id: RefreshId, pub scope: CredentialScope, pub refresh_token: SecretString, pub issuer: Option<OAuthIssuer>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct WaiterCompletion => "The answer for one waiting caller." {
        pub waiter: WaiterId, pub result: Result<Option<DatabricksTokens>, DatabricksError>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct WriteOutcome => "The outcome of a store write." {
        pub result: Result<(), DatabricksError>, pub completions: Vec<WaiterCompletion>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct Mutation => "A save or clear: perform `write` and answer `cancelled` waiters." {
        pub write: StoreWrite, pub cancelled: Vec<WaiterCompletion>,
    }
    #[derive(Clone, PartialEq, Eq)] struct PendingWrite {
        id: WriteId, value: Option<Vec<u8>>, tokens: Option<DatabricksTokens>, refresh: Option<RefreshId>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] struct Refresh { id: RefreshId, saved_issuer: Option<OAuthIssuer>, waiters: BTreeSet<WaiterId> }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] struct ScopeState { generation: u64, refresh: Option<Refresh>, pending: Option<PendingWrite>, sign_in: Option<u64> }
    #[derive(Debug, Default)] pub struct TokenManager => "Per-process token state for every credential scope." { scopes: BTreeMap<CredentialScope, ScopeState>, next_id: u64 }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum LookupMode => "What a lookup is for." { Cached, Rejected(DatabricksTokens) }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum LookupStep => "The next thing a lookup needs." {
        Write(StoreWrite), Load(LoadTicket), Ready(Option<DatabricksTokens>),
        StartRefresh { refresh: RefreshTicket, waiter: WaiterId }, Wait { waiter: WaiterId },
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum RefreshStep => "What a refresh result needs next." {
        Persist(StoreWrite), Completed(Vec<WaiterCompletion>), Discarded,
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum CredentialFault => "A debug-build fault for manual recovery testing." {
        ClearedAccessToken, RejectedAccessToken, ClearedRefreshToken,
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
impl fmt::Debug for PendingWrite {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PendingWrite")
            .field("id", &self.id)
            .field("save", &self.value.is_some())
            .field("refresh", &self.refresh)
            .finish_non_exhaustive()
    }
}

impl SignIn {
    methods! { #[must_use] pub const fn scope(&self) -> &CredentialScope => "The scope being signed in to." { &self.scope } }
}
impl LoadTicket {
    methods! {
        #[must_use] pub fn key(&self) -> SecureStoreKey => "The item to read." { self.scope.store_key() }
        #[must_use] pub const fn scope(&self) -> &CredentialScope => "The scope being looked up." { &self.scope }
    }
}

impl TokenManager {
    methods! {
        #[must_use] pub fn new() -> Self => "An empty manager." { Self::default() }
        const fn next(&mut self) -> u64 { self.next_id = self.next_id.wrapping_add(1); self.next_id }
        fn state(&mut self, scope: &CredentialScope) -> &mut ScopeState { self.scopes.entry(scope.clone()).or_default() }
        pub fn lookup(&mut self, scope: &CredentialScope, mode: LookupMode) -> LookupStep => "Starts (or continues) a lookup for `scope`." {
            if let Some(write) = self.pending_write(scope) { return LookupStep::Write(write); }
            if mode == LookupMode::Cached && let Some(waiter) = self.join_refresh(scope) { return LookupStep::Wait { waiter }; }
            let generation = self.state(scope).generation;
            LookupStep::Load(build! { LoadTicket { scope: scope.clone(), mode, generation } })
        }
        /// Continues a lookup with the store's answer for `ticket`.
        /// # Errors
        /// Storage, credential-decoding, or `CredentialsChanged` (for rejected lookups).
        pub fn loaded(&mut self, ticket: LoadTicket, loaded: Result<Option<Vec<u8>>, SecureStoreError>, now_ms: u64) -> Result<LookupStep, DatabricksError> {
            let bytes = loaded?;
            let LoadTicket { scope, mode, generation } = ticket;
            let state = self.state(&scope);
            if state.generation != generation || state.pending.is_some() { return Ok(self.lookup(&scope, mode)); }
            let Some(bytes) = bytes else { return Ok(LookupStep::Ready(None)); };
            let saved = decode_record(&bytes)?;
            lut! { mode;
                LookupMode::Cached => {
                    if let Some(waiter) = self.join_refresh(&scope) { return Ok(LookupStep::Wait { waiter }); }
                    if is_usable(&saved, now_ms) { return Ok(LookupStep::Ready(Some(saved))); }
                };
                LookupMode::Rejected(rejected) => {
                    if saved != rejected { return Err(DatabricksError::CredentialsChanged); }
                    if let Some(waiter) = self.join_refresh(&scope) { return Ok(LookupStep::Wait { waiter }); }
                };
            }
            Ok(self.start_refresh(&scope, saved))
        }
        fn join_refresh(&mut self, scope: &CredentialScope) -> Option<WaiterId> {
            let waiter = WaiterId(self.next());
            self.state(scope).refresh.as_mut()?.waiters.insert(waiter);
            Some(waiter)
        }
        fn start_refresh(&mut self, scope: &CredentialScope, saved: DatabricksTokens) -> LookupStep {
            let (id, waiter) = (RefreshId(self.next()), WaiterId(self.next()));
            self.state(scope).refresh = Some(build! { Refresh { id, saved_issuer: saved.issuer.clone(), waiters: BTreeSet::from([waiter]) } });
            build! { LookupStep::StartRefresh { refresh: build! { RefreshTicket { id, scope: scope.clone(), refresh_token: saved.refresh_token, issuer: saved.issuer } }, waiter } }
        }
        pub fn refresh_finished(&mut self, refresh: RefreshId, result: Result<DatabricksTokens, DatabricksError>) -> RefreshStep => "Applies a refresh result." {
            let Some((scope, saved_issuer)) = self.scopes.iter().find_map(|(sc, st)| {
                st.refresh.as_ref().filter(|c| c.id == refresh && st.pending.is_none()).map(|c| (sc.clone(), c.saved_issuer.clone()))
            }) else { return RefreshStep::Discarded; };
            let result = result.and_then(|t| if t.issuer == saved_issuer { Ok(t) } else { Err(DatabricksError::InvalidTokenResponse) });
            let (value, tokens) = lut! { result;
                Ok(t) => lut! { encode_record(&t); Ok(bytes) => (Some(bytes), Some(t)); Err(e) => return RefreshStep::Completed(self.finish_refresh(&scope, &Err(e))); };
                Err(DatabricksError::InvalidRefreshGrant) => (None, None);
                Err(e) => return RefreshStep::Completed(self.finish_refresh(&scope, &Err(e)));
            };
            let id = WriteId(self.next());
            self.state(&scope).pending = Some(build! { PendingWrite { id, value: value.clone(), tokens, refresh: Some(refresh) } });
            RefreshStep::Persist(build! { StoreWrite { id, key: scope.store_key(), value } })
        }
        fn finish_refresh(&mut self, scope: &CredentialScope, result: &Result<Option<DatabricksTokens>, DatabricksError>) -> Vec<WaiterCompletion> {
            self.state(scope).refresh.take().map_or_else(Vec::new, |r| {
                r.waiters.into_iter().map(|waiter| build! { WaiterCompletion { waiter, result: result.clone() } }).collect()
            })
        }
        pub fn write_finished(&mut self, write: WriteId, result: Result<(), SecureStoreError>) -> WriteOutcome => "Records a store write's outcome." {
            let result = result.map_err(DatabricksError::Storage);
            let Some((scope, pending)) = self.scopes.iter().find_map(|(sc, st)| {
                st.pending.as_ref().filter(|p| p.id == write).map(|p| (sc.clone(), p.clone()))
            }) else { return build! { WriteOutcome { result, completions: Vec::new() } }; };
            if result.is_ok() { self.state(&scope).pending = None; }
            let completions = match pending.refresh {
                Some(r) if self.state(&scope).refresh.as_ref().is_some_and(|c| c.id == r) => {
                    let answer = result.clone().map(|()| pending.tokens);
                    self.finish_refresh(&scope, &answer)
                }
                _ => Vec::new(),
            };
            build! { WriteOutcome { result, completions } }
        }
        pub fn cancel_waiter(&mut self, waiter: WaiterId) -> Option<WaiterCompletion> => "Cancels one waiter." {
            self.scopes.values_mut().filter_map(|s| s.refresh.as_mut()).any(|r| r.waiters.remove(&waiter))
                .then_some(build! { WaiterCompletion { waiter, result: Err(DatabricksError::Cancelled) } })
        }
        pub fn begin_sign_in(&mut self, scope: &CredentialScope) -> SignIn => "Starts an interactive sign-in for `scope`." {
            let id = self.next();
            self.state(scope).sign_in = Some(id);
            build! { SignIn { scope: scope.clone(), id } }
        }
        pub fn end_sign_in(&mut self, sign_in: &SignIn) => "Ends a sign-in that will not commit." {
            let state = self.state(&sign_in.scope);
            if state.sign_in == Some(sign_in.id) { state.sign_in = None; }
        }
        /// Commits a sign-in's tokens.
        /// # Errors
        /// [`DatabricksError::Cancelled`] when superseded, or see [`TokenManager::save`].
        pub fn save_signed_in(&mut self, sign_in: &SignIn, tokens: &DatabricksTokens) -> Result<Mutation, DatabricksError> {
            if self.state(&sign_in.scope).sign_in != Some(sign_in.id) { return Err(DatabricksError::Cancelled); }
            self.save(&sign_in.scope, tokens)
        }
        /// Replaces the saved bundle for `scope`.
        /// # Errors
        /// [`DatabricksError::InvalidCredentialData`] for invalid tokens.
        pub fn save(&mut self, scope: &CredentialScope, tokens: &DatabricksTokens) -> Result<Mutation, DatabricksError> {
            let bytes = encode_record(tokens)?;
            Ok(self.mutate(scope, Some(bytes), Some(tokens.clone())))
        }
        pub fn clear(&mut self, scope: &CredentialScope) -> Mutation => "Deletes the saved bundle for `scope`." { self.mutate(scope, None, None) }
        fn mutate(&mut self, scope: &CredentialScope, value: Option<Vec<u8>>, tokens: Option<DatabricksTokens>) -> Mutation {
            let id = WriteId(self.next());
            let cancelled = self.finish_refresh(scope, &Err(DatabricksError::Cancelled));
            let state = self.state(scope);
            state.sign_in = None;
            state.generation = state.generation.wrapping_add(1);
            state.pending = Some(build! { PendingWrite { id, value: value.clone(), tokens, refresh: None } });
            build! { Mutation { write: build! { StoreWrite { id, key: scope.store_key(), value } }, cancelled } }
        }
        /// Whether `candidate` is still the durable bundle for `scope`.
        /// # Errors
        /// Storage or record-decoding errors.
        pub fn is_current(&self, scope: &CredentialScope, stored: Result<Option<Vec<u8>>, SecureStoreError>, candidate: &DatabricksTokens) -> Result<bool, DatabricksError> {
            let stored = stored?;
            if self.scopes.get(scope).is_some_and(|s| s.pending.is_some()) { return Ok(false); }
            stored.map_or(Ok(false), |bytes| Ok(&decode_record(&bytes)? == candidate))
        }
        fn pending_write(&self, scope: &CredentialScope) -> Option<StoreWrite> {
            let p = self.scopes.get(scope)?.pending.as_ref()?;
            Some(build! { StoreWrite { id: p.id, key: scope.store_key(), value: p.value.clone() } })
        }
    }
}

impl CredentialFault {
    methods! {
        #[must_use] pub fn apply(self, saved: &DatabricksTokens, now_ms: u64) -> DatabricksTokens => "`saved` with only this fault's fields changed." {
            let cleared = SecretString::new(DEBUG_CLEARED_TOKEN);
            lut! { self;
                Self::ClearedAccessToken => build! { DatabricksTokens { access_token: cleared, expires_at_ms: 0, ..saved.clone() } };
                Self::RejectedAccessToken => build! { DatabricksTokens { access_token: cleared, expires_at_ms: saved.expires_at_ms.max(now_ms.saturating_add(600_000)), ..saved.clone() } };
                Self::ClearedRefreshToken => build! { DatabricksTokens { access_token: cleared.clone(), refresh_token: cleared, expires_at_ms: 0, ..saved.clone() } };
            }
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
        let (mut h, sc) = (TokenHarness::new(NOW), default_scope());
        assert_eq!(h.tokens(&sc), Ok(None));
        let valid = tokens("test-access", "test-refresh", 3_000_000, None);
        h.save(&sc, &valid).unwrap();
        let mut restored = h.with_new_manager();
        let (mut hm, rot, fresh) = (
            TokenHarness::new(NOW),
            tokens("next", "nr", 3_000_000, None),
            tokens("a", "r", NOW + 60_001, None),
        );
        hm.put(&sc, &tokens("a", "r", NOW + 60_000, None));
        hm.auto_refresh = Some(Ok(rot.clone()));
        let (mut cw, sb) = (
            TokenHarness::new(NOW),
            scope(&format!("https://adb-123.{AZURE_WORKSPACE_DOMAIN}")),
        );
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
        let (mut ac, p) = (TokenHarness::new(NOW), tokens("p", "pr", 3_000_000, None));
        ac.put(&sc, &tokens("a", "r", 900_000, None));
        let w = ac.begin(&sc);
        assert!(ac.manager.cancel_waiter(w).is_some());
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
        let (einv, kept) = (h.tokens(&sc), h.stored(&sc));
        h.auto_refresh = Some(Err(E::InvalidRefreshGrant));
        let (cleared, gone, other_kept) = (h.tokens(&sc), h.stored(&sc), h.stored(&other));
        h.store.fail_get.set(true);
        let fail_get = h.tokens(&sc);
        h.store.fail_get.set(false);
        h.store.insert(&sc.store_key(), b"not-json");
        let (mut wr, rot) = (
            TokenHarness::new(NOW),
            tokens("rot-a", "rot-r", 3_000_000, saved.issuer.clone()),
        );
        wr.put(&sc, &saved);
        wr.store.fail_set.set(true);
        wr.auto_refresh = Some(Ok(rot.clone()));
        let fail_set = wr.tokens(&sc);
        wr.store.fail_set.set(false);
        let (retried, ref_cnt, stored_rot) = (wr.tokens(&sc), wr.refreshes.len(), wr.stored(&sc));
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
            let (w, newer) = (rh.begin(&sc), tokens("new", "nr", 3_000_000, None));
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
        let (mut rej, cur, rot2) = (
            TokenHarness::new(NOW),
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
        let (muta, enc) = (
            mgr.save(&sc, &newer).unwrap(),
            encode_record(&newer).unwrap(),
        );
        let (clr, r_fault) = (
            CredentialFault::ClearedAccessToken.apply(&newer, NOW),
            CredentialFault::ClearedRefreshToken.apply(&newer, NOW),
        );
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
