//! Shared fixtures and harnesses for the Databricks tests.

use super::attempt::OAuthAttempt;
use super::config::OAuthConfiguration;
use super::error::DatabricksError;
use super::issuer::OAuthIssuer;
use super::query;
use super::scope::CredentialScope;
use super::token_manager::{
    LookupMode, LookupStep, Mutation, RefreshStep, RefreshTicket, SignIn, StoreWrite, TokenManager,
    WaiterCompletion, WaiterId,
};
use super::tokens::{DatabricksTokens, decode_record, encode_record};
use crate::auth::testing::{MemoryStore, body_text};
use crate::auth::{EntropySource, SecretString, SecureStore as _, SecureStoreError};
use crate::http::HttpRequest;
use crate::macros::{build, fmt, lut, methods, pub_enums, pub_structs};
use futures::executor::block_on;
use std::collections::BTreeMap;
use std::rc::Rc;
use url::Url;

pub(super) const REDIRECT: &str = "https://login.databricks.com/mobile-redirect";
pub(super) const ACCOUNT_ISSUER: &str =
    "https://accounts.cloud.databricks.com/oidc/accounts/test-account";
pub(super) const TOKEN_BODY: &str = r#"{"access_token":"opaque-access","refresh_token":"opaque-refresh","token_type":"Bearer","expires_in":120}"#;

pub_enums! { #[derive(Debug)] pub(super) enum Driven { Ready(Option<DatabricksTokens>), Waiting(WaiterId) } }
pub_structs! {
    #[derive(Debug)] pub(super) struct TokenHarness {
        pub(super) manager: TokenManager, pub(super) store: Rc<MemoryStore>, pub(super) now_ms: u64,
        pub(super) refreshes: Vec<RefreshTicket>, pub(super) auto_refresh: Option<Result<DatabricksTokens, DatabricksError>>,
        completions: BTreeMap<WaiterId, Result<Option<DatabricksTokens>, DatabricksError>>,
    }
}

methods! {
    pub(super) fn url(raw: &str) -> Url { Url::parse(raw).unwrap_or_else(|error| panic!("{raw}: {error}")) }
    pub(super) fn config_with(client_id: &str) -> OAuthConfiguration { OAuthConfiguration::new(client_id, REDIRECT).unwrap() }
    pub(super) fn config() -> OAuthConfiguration { config_with("test-client") }
    pub(super) fn scope(raw: &str) -> CredentialScope { CredentialScope::new(&url(raw), &config()).unwrap() }
    pub(super) fn scope_for_client(raw: &str, client_id: &str) -> CredentialScope { CredentialScope::new(&url(raw), &config_with(client_id)).unwrap() }
    pub(super) fn attempt_for(raw: &str, entropy: &dyn EntropySource) -> OAuthAttempt { OAuthAttempt::new(&url(raw), &config(), entropy).unwrap() }
    pub(super) fn tokens(access: &str, refresh: &str, expires_at_ms: u64, issuer: Option<OAuthIssuer>) -> DatabricksTokens {
        build! { DatabricksTokens { access_token: SecretString::new(access), refresh_token: SecretString::new(refresh), expires_at_ms, issuer } }
    }
    pub(super) fn discovery_body(issuer: &str) -> String { fmt! { r#"{{"issuer":"{issuer}","token_endpoint":"{issuer}/v1/token"}}"# } }
    pub(super) fn form_fields(request: &HttpRequest) -> BTreeMap<String, String> {
        query::items(&body_text(request)).unwrap().into_iter().map(|i| (i.name, i.value.unwrap())).collect()
    }
}

impl TokenHarness {
    methods! {
        pub(super) fn new(now_ms: u64) -> Self { Self::with_store(Rc::new(MemoryStore::default()), now_ms) }
        pub(super) fn with_store(store: Rc<MemoryStore>, now_ms: u64) -> Self { build! { Self { manager: TokenManager::new(), store, now_ms, refreshes: Vec::new(), auto_refresh: None, completions: BTreeMap::new() } } }
        pub(super) fn with_new_manager(&self) -> Self { Self::with_store(Rc::clone(&self.store), self.now_ms) }
        pub(super) fn put(&self, scope: &CredentialScope, tokens: &DatabricksTokens) { self.store.insert(&scope.store_key(), &encode_record(tokens).unwrap()); }
        pub(super) fn stored(&self, scope: &CredentialScope) -> Option<DatabricksTokens> { Some(decode_record(&self.store.value(&scope.store_key())?).unwrap()) }
        pub(super) fn perform(&self, write: &StoreWrite) -> Result<(), SecureStoreError> {
            write.value.as_ref().map_or_else(|| block_on(self.store.delete(write.key.clone())), |b| block_on(self.store.set(write.key.clone(), b.clone())))
        }
        fn record(&mut self, completions: Vec<WaiterCompletion>) { for item in completions { assert!(self.completions.insert(item.waiter, item.result).is_none(), "waiter answered once"); } }
        fn finish_write(&mut self, write: &StoreWrite) -> Result<(), DatabricksError> {
            let outcome = self.manager.write_finished(write.id, self.perform(write));
            self.record(outcome.completions);
            outcome.result
        }
        pub(super) fn drive(&mut self, scope: &CredentialScope, mode: &LookupMode) -> Result<Driven, DatabricksError> {
            let mut step = self.manager.lookup(scope, mode.clone());
            loop {
                step = lut! { step;
                    LookupStep::Write(write) => { self.finish_write(&write)?; self.manager.lookup(scope, mode.clone()) };
                    LookupStep::Load(ticket) => { let loaded = block_on(self.store.get(ticket.key())); self.manager.loaded(ticket, loaded, self.now_ms)? };
                    LookupStep::Ready(tokens) => return Ok(Driven::Ready(tokens));
                    LookupStep::StartRefresh { refresh, waiter } => { self.refreshes.push(refresh); return Ok(Driven::Waiting(waiter)); };
                    LookupStep::Wait { waiter } => return Ok(Driven::Waiting(waiter));
                };
            }
        }
        pub(super) fn begin(&mut self, scope: &CredentialScope) -> WaiterId {
            match self.drive(scope, &LookupMode::Cached) { Ok(Driven::Waiting(waiter)) => waiter, other => panic!("expected to wait for a refresh, got {other:?}") }
        }
        pub(super) fn tokens(&mut self, scope: &CredentialScope) -> Result<Option<DatabricksTokens>, DatabricksError> {
            let auto = self.auto_refresh.clone();
            self.complete_with(scope, &LookupMode::Cached, |_| auto.expect("no auto"))
        }
        pub(super) fn refresh_rejected(&mut self, scope: &CredentialScope, rejected: &DatabricksTokens) -> Result<Option<DatabricksTokens>, DatabricksError> {
            let auto = self.auto_refresh.clone();
            self.complete_with(scope, &LookupMode::Rejected(rejected.clone()), |_| auto.expect("no auto"))
        }
        pub(super) fn finish_refresh(&mut self, index: usize, result: Result<DatabricksTokens, DatabricksError>) {
            match self.manager.refresh_finished(self.refreshes[index].id, result) {
                RefreshStep::Persist(write) => { let outcome = self.manager.write_finished(write.id, self.perform(&write)); self.record(outcome.completions); }
                RefreshStep::Completed(completions) => self.record(completions),
                RefreshStep::Discarded => {}
            }
        }
        pub(super) fn result(&self, waiter: WaiterId) -> Option<Result<Option<DatabricksTokens>, DatabricksError>> { self.completions.get(&waiter).cloned() }
        fn apply(&mut self, mutation: Mutation) -> Result<(), DatabricksError> { self.record(mutation.cancelled); self.finish_write(&mutation.write) }
        pub(super) fn save(&mut self, scope: &CredentialScope, tokens: &DatabricksTokens) -> Result<(), DatabricksError> { let m = self.manager.save(scope, tokens)?; self.apply(m) }
        pub(super) fn save_signed_in(&mut self, sign_in: &SignIn, tokens: &DatabricksTokens) -> Result<(), DatabricksError> { let m = self.manager.save_signed_in(sign_in, tokens)?; self.apply(m) }
        pub(super) fn clear(&mut self, scope: &CredentialScope) -> Result<(), DatabricksError> { let m = self.manager.clear(scope); self.apply(m) }
        pub(super) fn is_current(&self, scope: &CredentialScope, candidate: &DatabricksTokens) -> Result<bool, DatabricksError> { self.manager.is_current(scope, block_on(self.store.get(scope.store_key())), candidate) }
    }
    pub(super) fn complete_with(
        &mut self,
        scope: &CredentialScope,
        mode: &LookupMode,
        refresh: impl FnOnce(&RefreshTicket) -> Result<DatabricksTokens, DatabricksError>,
    ) -> Result<Option<DatabricksTokens>, DatabricksError> {
        match self.drive(scope, mode)? {
            Driven::Ready(tokens) => Ok(tokens),
            Driven::Waiting(waiter) => {
                let idx = self.refreshes.len() - 1;
                let res = refresh(&self.refreshes[idx]);
                self.finish_refresh(idx, res);
                self.result(waiter).expect("waiter was not answered")
            }
        }
    }
}
