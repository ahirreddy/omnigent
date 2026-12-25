//! Databricks workspace sign-in host driver.

#![allow(
    clippy::significant_drop_tightening,
    reason = "each critical section applies one machine step and answers its waiters atomically"
)]

use std::collections::HashMap;
use std::fmt;
use std::sync::{Arc, Mutex};

use futures::channel::oneshot;
use omnigent_core::auth::SecureStore as _;
use omnigent_core::auth::SecureStoreError;
use omnigent_core::auth::databricks::login::{BrowserOutcome, LoginId};
use omnigent_core::auth::databricks::token_manager::{
    LoadTicket, LookupMode, LookupStep, RefreshStep, RefreshTicket, StoreWrite, WaiterCompletion,
    WaiterId, refresh_due_in_ms,
};
use omnigent_core::auth::databricks::{
    CredentialScope, DatabricksError, DatabricksTokens, LoginManager, OAuthClient,
    OAuthConfiguration, TokenManager,
};
use url::Url;

use crate::client::{ClientCore, Inner, RENEWAL_RETRY_MS};
use crate::connection::{DatabricksOAuthSettings, Resolved};
use crate::engine::{Msg, lock};
use crate::errors::{CoreError, DatabricksErrorKind};
use crate::events::{ConnectedServer, ConnectionPhase, DatabricksChallenge};
use crate::macros::session_methods;

type Answer = Result<Option<DatabricksTokens>, DatabricksError>;

#[derive(Default)]
struct DatabricksState {
    tokens: TokenManager,
    login: LoginManager,
    attempts: HashMap<u64, LoginId>,
    next_attempt: u64,
    waiters: HashMap<WaiterId, oneshot::Sender<Answer>>,
}

pub(crate) struct DatabricksAuth {
    configuration: Result<OAuthConfiguration, DatabricksError>,
    state: Mutex<DatabricksState>,
}

impl fmt::Debug for DatabricksAuth {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("DatabricksAuth")
            .field("configured", &self.configuration.is_ok())
            .finish_non_exhaustive()
    }
}

enum Next {
    Write(StoreWrite),
    Load(LoadTicket),
    Ready(Option<DatabricksTokens>),
    Refresh(RefreshTicket, oneshot::Receiver<Answer>),
    Wait(oneshot::Receiver<Answer>),
}

impl DatabricksState {
    fn waiter(&mut self, id: WaiterId) -> oneshot::Receiver<Answer> {
        let (tx, rx) = oneshot::channel();
        self.waiters.insert(id, tx);
        rx
    }

    fn settle(&mut self, step: LookupStep) -> Next {
        match step {
            LookupStep::Write(w) => Next::Write(w),
            LookupStep::Load(t) => Next::Load(t),
            LookupStep::Ready(t) => Next::Ready(t),
            LookupStep::StartRefresh { refresh, waiter } => {
                Next::Refresh(refresh, self.waiter(waiter))
            }
            LookupStep::Wait { waiter } => Next::Wait(self.waiter(waiter)),
        }
    }

    fn deliver(&mut self, completions: Vec<WaiterCompletion>) {
        for c in completions {
            if let Some(tx) = self.waiters.remove(&c.waiter)
                && let Err(unheard) = tx.send(c.result)
            {
                drop(unheard);
            }
        }
    }

    fn cancel_login(&mut self) {
        self.attempts.clear();
        let Self { login, tokens, .. } = self;
        login.cancel(tokens);
    }
}

impl DatabricksAuth {
    pub(crate) fn new(settings: &DatabricksOAuthSettings) -> Self {
        Self {
            configuration: OAuthConfiguration::new(&settings.client_id, &settings.redirect_url),
            state: Mutex::new(DatabricksState::default()),
        }
    }

    fn configuration(&self) -> Result<&OAuthConfiguration, CoreError> {
        self.configuration
            .as_ref()
            .map_err(|e| CoreError::from(e.clone()))
    }

    pub(crate) fn reset_login(&self) {
        lock(&self.state).cancel_login();
    }

    fn with_login<T>(&self, f: impl FnOnce(&mut LoginManager, &mut TokenManager) -> T) -> T {
        let mut state = lock(&self.state);
        let DatabricksState { login, tokens, .. } = &mut *state;
        f(login, tokens)
    }
}

fn not_databricks() -> CoreError {
    CoreError::invalid_state("Connect to a Databricks workspace server before signing in.")
}

fn store_unavailable(error: CoreError) -> SecureStoreError {
    SecureStoreError::Other {
        message: error.to_string(),
    }
}

impl Inner {
    fn databricks_auth(&self) -> Result<&DatabricksAuth, CoreError> {
        self.databricks.as_deref().ok_or_else(|| CoreError::Databricks {
            kind: DatabricksErrorKind::NotConfigured,
            message: "This build has no Databricks OAuth client, so it cannot sign in to a Databricks workspace.".to_owned(),
            requires_sign_in: false,
        })
    }

    fn databricks_scope(&self, resolved: &Resolved) -> Result<CredentialScope, CoreError> {
        let workspace = resolved
            .databricks_workspace
            .as_ref()
            .ok_or_else(not_databricks)?;
        Ok(CredentialScope::new(
            workspace,
            self.databricks_auth()?.configuration()?,
        )?)
    }

    async fn persist(
        &self,
        auth: &DatabricksAuth,
        write: &StoreWrite,
    ) -> Result<(), DatabricksError> {
        let res = match self.store().map_err(store_unavailable) {
            Ok(store) => match &write.value {
                Some(bytes) => store.set(write.key.clone(), bytes.clone()).await,
                None => store.delete(write.key.clone()).await,
            },
            Err(e) => Err(e),
        };
        let mut state = lock(&auth.state);
        let outcome = state.tokens.write_finished(write.id, res);
        state.deliver(outcome.completions);
        outcome.result
    }

    async fn databricks_tokens(
        self: &Arc<Self>,
        scope: &CredentialScope,
        mode: &LookupMode,
    ) -> Answer {
        let auth = self
            .databricks
            .as_ref()
            .ok_or(DatabricksError::InvalidClientId)?;
        let lookup = |auth: &DatabricksAuth| {
            let mut s = lock(&auth.state);
            let step = s.tokens.lookup(scope, mode.clone());
            s.settle(step)
        };
        let mut next = lookup(auth);
        loop {
            next = match next {
                Next::Write(write) => {
                    self.persist(auth, &write).await?;
                    lookup(auth)
                }
                Next::Load(ticket) => {
                    let loaded = match self.store().map_err(store_unavailable) {
                        Ok(store) => store.get(ticket.key()).await,
                        Err(e) => Err(e),
                    };
                    let mut s = lock(&auth.state);
                    let step = s.tokens.loaded(ticket, loaded, self.host.unix_ms())?;
                    s.settle(step)
                }
                Next::Ready(tokens) => return Ok(tokens),
                Next::Refresh(refresh, answer) => {
                    let (inner, auth) = (Arc::clone(self), Arc::clone(auth));
                    self.host.spawn(async move {
                        inner.run_refresh(&auth, refresh).await;
                    });
                    return answer.await.unwrap_or(Err(DatabricksError::Cancelled));
                }
                Next::Wait(answer) => {
                    return answer.await.unwrap_or(Err(DatabricksError::Cancelled));
                }
            };
        }
    }

    async fn run_refresh(self: Arc<Self>, auth: &DatabricksAuth, refresh: RefreshTicket) {
        let res = OAuthClient::new(&self.transport)
            .refresh(
                &refresh.scope,
                &refresh.refresh_token,
                refresh.issuer.as_ref(),
                self.host.unix_ms(),
            )
            .await;
        let step = lock(&auth.state).tokens.refresh_finished(refresh.id, res);
        match step {
            RefreshStep::Persist(write) => {
                if let Err(e) = self.persist(auth, &write).await {
                    self.emit_connection_error(e);
                }
            }
            RefreshStep::Completed(done) => lock(&auth.state).deliver(done),
            RefreshStep::Discarded => {}
        }
    }

    pub(crate) async fn connect_databricks(
        self: &Arc<Self>,
        generation: u64,
        resolved: &Resolved,
        expected_user_id: Option<String>,
    ) -> Result<ConnectionPhase, CoreError> {
        let base_url = resolved.endpoint.base_url().to_owned();
        let scope = match self.databricks_scope(resolved) {
            Ok(s) => s,
            Err(e) => return Err(self.fail(&base_url, e)),
        };
        let tokens = self.databricks_tokens(&scope, &LookupMode::Cached).await;
        self.check_generation(generation)?;
        match tokens {
            Ok(Some(tokens)) => {
                let server = self
                    .establish(
                        generation,
                        resolved,
                        Some(tokens.access_token.clone()),
                        expected_user_id,
                    )
                    .await?;
                let delay = refresh_due_in_ms(&tokens, self.host.unix_ms());
                self.schedule_databricks_retry(generation, resolved, &scope, delay);
                Ok(ConnectionPhase::Connected { server })
            }
            Ok(None) => Ok(self.sign_in_required(resolved, None)),
            Err(error) => {
                let error = CoreError::from(error);
                if error.requires_sign_in() {
                    Ok(self.sign_in_required(resolved, Some(error)))
                } else {
                    Err(self.fail(&base_url, error))
                }
            }
        }
    }

    fn schedule_databricks_retry(
        self: &Arc<Self>,
        generation: u64,
        resolved: &Resolved,
        scope: &CredentialScope,
        delay_ms: u64,
    ) {
        let (resolved, scope) = (resolved.clone(), scope.clone());
        self.schedule_renewal_task(generation, delay_ms, move |inner| {
            inner.renew_databricks(generation, resolved, scope)
        });
    }

    async fn renew_databricks(
        self: Arc<Self>,
        generation: u64,
        resolved: Resolved,
        scope: CredentialScope,
    ) {
        if self.check_generation(generation).is_err() {
            return;
        }
        let tokens = self.databricks_tokens(&scope, &LookupMode::Cached).await;
        if self.check_generation(generation).is_err() {
            return;
        }
        match tokens {
            Ok(Some(tokens)) => {
                if self
                    .rotate_credential(
                        generation,
                        &resolved,
                        tokens.access_token.clone(),
                        Some(tokens.expires_at_ms),
                    )
                    .await
                {
                    let delay = refresh_due_in_ms(&tokens, self.host.unix_ms());
                    self.schedule_databricks_retry(generation, &resolved, &scope, delay);
                }
            }
            Ok(None) => self.disconnect_and_require_sign_in(
                &resolved,
                DatabricksError::ReauthenticationRequired.into(),
            ),
            Err(e) if e.is_cancelled() => {}
            Err(error) => {
                let error = CoreError::from(error);
                if error.requires_sign_in() {
                    self.disconnect_and_require_sign_in(&resolved, error);
                } else {
                    self.emit_connection_error(error);
                    self.schedule_databricks_retry(generation, &resolved, &scope, RENEWAL_RETRY_MS);
                }
            }
        }
    }

    pub(crate) async fn forget_databricks_grant(
        &self,
        resolved: &Resolved,
    ) -> Result<(), CoreError> {
        let (auth, scope) = (self.databricks_auth()?, self.databricks_scope(resolved)?);
        let mutation = {
            let mut s = lock(&auth.state);
            s.cancel_login();
            let m = s.tokens.clear(&scope);
            s.deliver(m.cancelled);
            m.write
        };
        Ok(self.persist(auth, &mutation).await?)
    }
}

session_methods! {
    fn begin_databricks_sign_in(loopback_port: Option<u16>) -> Result<DatabricksChallenge> => raw |this| {
        let inner = &this.inner;
        let resolved = inner.resolved()?;
        let workspace = resolved.databricks_workspace.clone().ok_or_else(not_databricks)?;
        let auth = inner.databricks_auth()?;
        let cfg = match (auth.configuration()?, loopback_port) {
            (cfg, Some(port)) if cfg.is_loopback() => cfg.bound_to_port(port)?,
            (cfg, None) if !cfg.is_loopback() => cfg.clone(),
            (cfg, _) => return Err(CoreError::invalid_state(if cfg.is_loopback() {
                "This build signs in to Databricks through a loopback listener; pass its port."
            } else {
                "This build signs in to Databricks through the sign-in sheet, not a loopback port."
            })),
        };
        let entropy = inner.entropy()?;
        let (attempt_id, start) = {
            let mut state = lock(&auth.state);
            state.cancel_login();
            let DatabricksState { login, tokens, attempts, next_attempt, .. } = &mut *state;
            let start = login.start(tokens, &workspace, &cfg, entropy)?;
            *next_attempt = next_attempt.wrapping_add(1);
            attempts.insert(*next_attempt, start.id);
            (*next_attempt, start)
        };
        inner.post(Msg::Phase(ConnectionPhase::SigningIn { base_url: resolved.endpoint.base_url().to_owned() }));
        Ok(DatabricksChallenge {
            attempt_id, authorize_url: start.authorization_url,
            callback_host: start.callback_host, callback_path: start.callback_path,
        })
    };
    async fn complete_databricks_sign_in(attempt_id: u64, callback_url: String) -> ConnectedServer => raw |this| {
        let inner = &this.inner;
        let generation = lock(&inner.auth).generation;
        let resolved = inner.resolved()?;
        let auth = inner.databricks_auth()?;
        let login_id = lock(&auth.state)
            .attempts
            .remove(&attempt_id)
            .ok_or_else(|| CoreError::invalid_state("This sign-in is no longer in progress."))?;
        let fail = |e: DatabricksError| {
            let cancelled = e.is_cancelled();
            let error = CoreError::from(e);
            if !cancelled && inner.check_generation(generation).is_ok() {
                inner.sign_in_required(&resolved, Some(error.clone()));
            }
            error
        };
        let outcome = Url::parse(&callback_url).map_or(BrowserOutcome::MissingCallback, BrowserOutcome::Callback);
        let pending = auth.with_login(|l, t| l.browser_finished(t, login_id, outcome)).map_err(fail)?;
        let exchanged = OAuthClient::new(&inner.transport)
            .exchange(&pending.attempt, &pending.authorization, inner.host.unix_ms())
            .await;
        inner.check_generation(generation)?;
        let commit = auth.with_login(|l, t| l.exchange_finished(t, login_id, exchanged)).map_err(fail)?;
        lock(&auth.state).deliver(commit.mutation.cancelled.clone());
        let written = inner.persist(auth, &commit.mutation.write).await;
        let signed_in = auth.with_login(|l, t| l.commit_finished(t, login_id, written)).map_err(fail)?;
        inner.check_generation(generation)?;
        let scope = inner.databricks_scope(&resolved)?;
        let server = inner.establish(generation, &resolved, Some(signed_in.access_token.clone()), None).await?;
        let delay = refresh_due_in_ms(&signed_in, inner.host.unix_ms());
        inner.schedule_databricks_retry(generation, &resolved, &scope, delay);
        Ok(server)
    };
    fn cancel_databricks_sign_in(attempt_id: u64) -> () => raw |this| {
        let Some(auth) = this.inner.databricks.as_ref() else { return };
        let removed = {
            let mut state = lock(&auth.state);
            let removed = state.attempts.remove(&attempt_id).is_some();
            if removed {
                let DatabricksState { login, tokens, .. } = &mut *state;
                login.cancel(tokens);
            }
            removed
        };
        if removed && let Ok(resolved) = this.inner.resolved() {
            this.inner.sign_in_required(&resolved, None);
        }
    };
}

#[cfg(test)]
#[path = "databricks_tests.rs"]
mod tests;
