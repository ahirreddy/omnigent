//! Workspace bootstrap, recovery and sign-out policy.

use std::collections::{BTreeMap, BTreeSet};

use url::Url;

use super::config::OAuthConfiguration;
use super::error::DatabricksError;
use super::scope::CredentialScope;
use super::token_manager::CredentialFault;
use super::tokens::DatabricksTokens;
use super::web_context::{SessionCookie, StoreIdentifier, WebContext, WorkspaceSession};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    pub const RECOVERY_COOLDOWN_MS: u64 = 60_000 => "Automatic recovery needs a healthy page since the last attempt and this cooldown.";
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum ConnectionIntent => "Why a bootstrap runs." { Connect, Recover }
    #[derive(Debug, Clone, PartialEq, Eq)] #[allow(clippy::large_enum_variant, reason = "one step per bootstrap phase, moved straight to the host; boxing buys nothing")] pub enum BootstrapStep => "The next thing the host must do for a bootstrap." {
        FinishPendingSignOut,
        LoadTokens { scope: CredentialScope },
        ResetWebStore,
        SignIn { workspace_url: Url, configuration: OAuthConfiguration },
        CreateSession { context: WebContext, tokens: DatabricksTokens },
        RefreshRejected { scope: CredentialScope, tokens: DatabricksTokens },
        CheckCredential { scope: CredentialScope, tokens: DatabricksTokens },
        InstallCookies { cookies: Vec<SessionCookie>, tokens: DatabricksTokens },
        Ready(WorkspaceSession),
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] enum Phase {
        PendingSignOut, LoadingTokens, ResettingStore, SigningIn, CreatingSession,
        Refreshing, CheckingBeforeInstall, Installing, CheckingAfterInstall, Done,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum SignOutStart => "What a sign-out request needs." { Run { scope: CredentialScope }, AlreadyRunning }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum WorkspaceStatusAction => "What to do about a main-frame HTTP status on a workspace page." { Recover, Fail(DatabricksError) }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum DebugFault => "A debug-menu fault for watching recovery against a real workspace." { SessionCookie, AccessToken, RejectedAccessToken, RefreshToken }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum DebugFaultPlan => "How to inject a [`DebugFault`]." { ClearSessionCookie, Credentials(CredentialFault) }
}

pub_structs! {
    #[derive(Debug, Clone)] pub struct WorkspaceBootstrap => "One bootstrap of one web context into its store." {
        context: WebContext, destination: WebContext, intent: ConnectionIntent, store: StoreIdentifier,
        generation: Option<u64>, phase: Phase, had_saved_grant: bool, refreshed_once: bool,
        credential: Option<DatabricksTokens>, session: Option<WorkspaceSession>, cancelled: bool,
    }
    #[derive(Debug, Clone, Default)] pub struct SignOutTracker => "Durable sign-out intent." {
        pending: BTreeSet<String>, running: BTreeSet<String>, generations: BTreeMap<String, u64>, next_generation: u64,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct RecoveryPolicy => "When an automatic (silent) recovery may run." {
        last_attempt_ms: Option<u64>, page_was_ready: bool,
    }
}

impl WorkspaceBootstrap {
    methods! {
        /// Starts a bootstrap of `context` into `store`.
        /// # Errors
        /// [`DatabricksError::WorkspaceChanged`] when `store` or `page_url` belongs to another workspace.
        pub fn start(context: &WebContext, store: StoreIdentifier, intent: ConnectionIntent, page_url: Option<&Url>, sign_outs: &SignOutTracker) -> Result<(Self, BootstrapStep), DatabricksError> {
            if store != context.store_identifier() { return Err(DatabricksError::WorkspaceChanged); }
            let destination = page_url.map_or_else(|| Ok(context.clone()), |u| context.navigating(u))?;
            let mut flow = build! { Self {
                context: context.clone(), destination, intent, store, generation: None, phase: Phase::PendingSignOut,
                had_saved_grant: false, refreshed_once: false, credential: None, session: None, cancelled: false,
            } };
            let step = choose! { sign_outs.is_pending(store) => BootstrapStep::FinishPendingSignOut; flow.load_tokens(sign_outs) };
            Ok((flow, step))
        }
        pub const fn cancel(&mut self) => "Cancels the bootstrap." { self.cancelled = true; }
        /// Fails unless the bootstrap may still mutate state.
        /// # Errors
        /// [`DatabricksError::Cancelled`] or [`DatabricksError::CredentialsChanged`].
        pub fn check_active(&self, sign_outs: &SignOutTracker) -> Result<(), DatabricksError> {
            if self.cancelled { return Err(DatabricksError::Cancelled); }
            if sign_outs.is_pending(self.store) || sign_outs.generation(self.store) != self.generation { return Err(DatabricksError::CredentialsChanged); }
            Ok(())
        }
        /// Check to run immediately before installing cookies.
        /// # Errors
        /// See [`WorkspaceBootstrap::check_active`], [`DatabricksError::CredentialsChanged`], or the store error.
        pub fn install_allowed(&self, sign_outs: &SignOutTracker, current: Result<bool, DatabricksError>) -> Result<(), DatabricksError> {
            self.check_active(sign_outs)?;
            choose! { current? => Ok(()); Err(DatabricksError::CredentialsChanged) }
        }
        fn load_tokens(&mut self, sign_outs: &SignOutTracker) -> BootstrapStep {
            self.generation = sign_outs.generation(self.store);
            self.phase = Phase::LoadingTokens;
            BootstrapStep::LoadTokens { scope: self.context.scope().clone() }
        }
        /// The pending sign-out finished.
        /// # Errors
        /// The cleanup's error ([`DatabricksError::SignOutIncomplete`]).
        pub fn sign_out_finished(&mut self, sign_outs: &SignOutTracker, result: Result<(), DatabricksError>) -> Result<BootstrapStep, DatabricksError> {
            self.expect_phase(Phase::PendingSignOut)?;
            result?;
            Ok(self.load_tokens(sign_outs))
        }
        /// The token lookup finished.
        /// # Errors
        /// Lookup error, [`DatabricksError::ReauthenticationRequired`], or [`WorkspaceBootstrap::check_active`].
        pub fn tokens_loaded(&mut self, sign_outs: &SignOutTracker, result: Result<Option<DatabricksTokens>, DatabricksError>) -> Result<BootstrapStep, DatabricksError> {
            self.expect_phase(Phase::LoadingTokens)?;
            let saved = result?;
            self.check_active(sign_outs)?;
            lut! { saved;
                Some(tokens) => { self.had_saved_grant = true; Ok(self.create_session(tokens)) };
                None if self.intent == ConnectionIntent::Recover => Err(DatabricksError::ReauthenticationRequired);
                None => { self.phase = Phase::ResettingStore; Ok(BootstrapStep::ResetWebStore) };
            }
        }
        /// The web store was reset.
        /// # Errors
        /// The reset's error, or see [`WorkspaceBootstrap::check_active`].
        pub fn web_store_reset(&mut self, sign_outs: &SignOutTracker, result: Result<(), DatabricksError>) -> Result<BootstrapStep, DatabricksError> {
            self.expect_phase(Phase::ResettingStore)?;
            result?;
            self.check_active(sign_outs)?;
            self.phase = Phase::SigningIn;
            Ok(build! { BootstrapStep::SignIn { workspace_url: self.context.page_url().clone(), configuration: self.context.configuration().clone() } })
        }
        /// The interactive sign-in finished.
        /// # Errors
        /// The sign-in's error, or see [`WorkspaceBootstrap::check_active`].
        pub fn signed_in(&mut self, sign_outs: &SignOutTracker, result: Result<DatabricksTokens, DatabricksError>) -> Result<BootstrapStep, DatabricksError> {
            self.expect_phase(Phase::SigningIn)?;
            let tokens = result?;
            self.check_active(sign_outs)?;
            Ok(self.create_session(tokens))
        }
        fn expect_phase(&self, phase: Phase) -> Result<(), DatabricksError> {
            choose! { self.cancelled || self.phase != phase => Err(DatabricksError::Cancelled); Ok(()) }
        }
        fn create_session(&mut self, tokens: DatabricksTokens) -> BootstrapStep {
            self.credential = Some(tokens.clone());
            self.phase = Phase::CreatingSession;
            build! { BootstrapStep::CreateSession { context: self.destination.clone(), tokens } }
        }
        fn credential(&self) -> Result<DatabricksTokens, DatabricksError> { self.credential.clone().ok_or(DatabricksError::Cancelled) }
        /// Session creation finished.
        /// # Errors
        /// The session error, or see [`WorkspaceBootstrap::check_active`].
        pub fn session_created(&mut self, sign_outs: &SignOutTracker, result: Result<WorkspaceSession, DatabricksError>) -> Result<BootstrapStep, DatabricksError> {
            self.expect_phase(Phase::CreatingSession)?;
            lut! { result;
                Err(DatabricksError::Rejected { status: 401 }) if self.had_saved_grant && !self.refreshed_once => {
                    self.check_active(sign_outs)?;
                    self.refreshed_once = true;
                    self.phase = Phase::Refreshing;
                    Ok(build! { BootstrapStep::RefreshRejected { scope: self.context.scope().clone(), tokens: self.credential()? } })
                };
                Err(error) => Err(error);
                Ok(session) => {
                    self.check_active(sign_outs)?;
                    self.session = Some(session);
                    self.phase = Phase::CheckingBeforeInstall;
                    self.check_credential()
                };
            }
        }
        fn check_credential(&self) -> Result<BootstrapStep, DatabricksError> {
            Ok(build! { BootstrapStep::CheckCredential { scope: self.context.scope().clone(), tokens: self.credential()? } })
        }
        /// The forced refresh after a 401 finished.
        /// # Errors
        /// Refresh error, [`DatabricksError::ReauthenticationRequired`], or [`WorkspaceBootstrap::check_active`].
        pub fn refreshed(&mut self, sign_outs: &SignOutTracker, result: Result<Option<DatabricksTokens>, DatabricksError>) -> Result<BootstrapStep, DatabricksError> {
            self.expect_phase(Phase::Refreshing)?;
            let refreshed = result?.ok_or(DatabricksError::ReauthenticationRequired)?;
            self.check_active(sign_outs)?;
            Ok(self.create_session(refreshed))
        }
        /// The credential check finished (before or after installing cookies).
        /// # Errors
        /// Store error, [`DatabricksError::CredentialsChanged`], or [`WorkspaceBootstrap::check_active`].
        pub fn credential_checked(&mut self, sign_outs: &SignOutTracker, current: Result<bool, DatabricksError>) -> Result<BootstrapStep, DatabricksError> {
            let after_install = lut! { self.phase;
                Phase::CheckingBeforeInstall if !self.cancelled => false;
                Phase::CheckingAfterInstall if !self.cancelled => true;
                _ => return Err(DatabricksError::Cancelled);
            };
            if sign_outs.is_pending(self.store) || !current? { return Err(DatabricksError::CredentialsChanged); }
            self.check_active(sign_outs)?;
            let session = self.session.clone().ok_or(DatabricksError::Cancelled)?;
            if after_install { self.phase = Phase::Done; Ok(BootstrapStep::Ready(session)) }
            else { self.phase = Phase::Installing; Ok(build! { BootstrapStep::InstallCookies { cookies: session.cookies, tokens: self.credential()? } }) }
        }
        /// The cookies were installed; `installed` is what the store now holds.
        /// # Errors
        /// Installation error, [`DatabricksError::MissingCookie`], or [`WorkspaceBootstrap::check_active`].
        pub fn cookies_installed(&mut self, sign_outs: &SignOutTracker, installed: Result<Vec<SessionCookie>, DatabricksError>, now_ms: u64) -> Result<BootstrapStep, DatabricksError> {
            self.expect_phase(Phase::Installing)?;
            let installed = installed?;
            self.check_active(sign_outs)?;
            let session = self.session.as_ref().ok_or(DatabricksError::Cancelled)?;
            if !session.has_installed_session_cookie(&installed, now_ms) { return Err(DatabricksError::MissingCookie); }
            self.phase = Phase::CheckingAfterInstall;
            self.check_credential()
        }
    }
}

impl SignOutTracker {
    methods! {
        #[must_use] pub fn new() -> Self => "No sign-outs pending." { Self::default() }
        #[must_use] pub fn restore(markers: impl IntoIterator<Item = String>) -> Self => "A tracker restored from persisted markers." {
            build! { Self { pending: markers.into_iter().collect(), ..Self::default() } }
        }
        #[must_use] pub fn pending_markers(&self) -> Vec<String> => "The markers to persist, sorted." { self.pending.iter().cloned().collect() }
        #[must_use] pub fn is_pending(&self, store: StoreIdentifier) -> bool => "Whether `store` has an unfinished sign-out." { self.pending.contains(&store.to_string()) }
        #[must_use] pub fn generation(&self, store: StoreIdentifier) -> Option<u64> => "The store's lifecycle generation." { self.generations.get(&store.to_string()).copied() }
        /// Begins (or joins) signing `context` out of `store`.
        /// # Errors
        /// [`DatabricksError::WorkspaceChanged`] when `store` belongs to another context.
        pub fn begin(&mut self, context: &WebContext, store: StoreIdentifier) -> Result<SignOutStart, DatabricksError> {
            if store != context.store_identifier() { return Err(DatabricksError::WorkspaceChanged); }
            let key = store.to_string();
            if self.running.contains(&key) { return Ok(SignOutStart::AlreadyRunning); }
            self.pending.insert(key.clone());
            self.running.insert(key.clone());
            self.next_generation = self.next_generation.wrapping_add(1);
            self.generations.insert(key, self.next_generation);
            Ok(SignOutStart::Run { scope: context.scope().clone() })
        }
        /// The cleanup for `store` finished.
        /// # Errors
        /// [`DatabricksError::SignOutIncomplete`] when it failed.
        pub fn finished(&mut self, store: StoreIdentifier, result: Result<(), DatabricksError>) -> Result<(), DatabricksError> {
            let key = store.to_string();
            self.running.remove(&key);
            result.map(|()| { self.pending.remove(&key); }).map_err(|cause| DatabricksError::SignOutIncomplete { cause: Box::new(cause) })
        }
    }
}

impl RecoveryPolicy {
    methods! {
        #[must_use] pub fn new() -> Self => "No attempt yet." { Self::default() }
        pub const fn mark_ready(&mut self) => "The page loaded and showed trusted app activity." { self.page_was_ready = true; }
        pub const fn begin(&mut self, now_ms: u64) -> bool => "Whether a recovery may start at `now_ms`." {
            if let Some(last) = self.last_attempt_ms && (!self.page_was_ready || now_ms.saturating_sub(last) < RECOVERY_COOLDOWN_MS) { return false; }
            self.last_attempt_ms = Some(now_ms);
            self.page_was_ready = false;
            true
        }
    }
}

impl DebugFault {
    methods! {
        /// The plan for this fault in `context`'s store `store`.
        /// # Errors
        /// [`DatabricksError::WorkspaceChanged`] when `store` belongs to another context.
        pub fn plan(self, context: &WebContext, store: StoreIdentifier) -> Result<DebugFaultPlan, DatabricksError> {
            if store != context.store_identifier() { return Err(DatabricksError::WorkspaceChanged); }
            Ok(lut! { self;
                Self::SessionCookie => DebugFaultPlan::ClearSessionCookie;
                Self::AccessToken => DebugFaultPlan::Credentials(CredentialFault::ClearedAccessToken);
                Self::RejectedAccessToken => DebugFaultPlan::Credentials(CredentialFault::RejectedAccessToken);
                Self::RefreshToken => DebugFaultPlan::Credentials(CredentialFault::ClearedRefreshToken);
            })
        }
    }
}

methods! {
    #[must_use] pub fn stops_auto_opening(saved_server_url: &str, context: &WebContext) -> bool => "Whether `saved_server_url` belongs to `context`." {
        Url::parse(saved_server_url).ok().and_then(|u| CredentialScope::new(&u, context.configuration()).ok()).is_some_and(|s| &s == context.scope())
    }
    #[must_use] pub const fn workspace_http_status_action(status: u16) -> Option<WorkspaceStatusAction> => "Action for a main-frame response status." {
        lut! { status;
            401 => Some(WorkspaceStatusAction::Recover);
            403 => Some(WorkspaceStatusAction::Fail(DatabricksError::Rejected { status: 403 }));
            _ => None;
        }
    }
}

#[cfg(test)]
mod tests;
