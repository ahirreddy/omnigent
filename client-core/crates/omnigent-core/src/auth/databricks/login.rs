//! Single-flight interactive sign-in policy.

use std::fmt;

use url::Url;

use super::attempt::{AuthorizationResponse, OAuthAttempt};
use super::config::OAuthConfiguration;
use super::error::DatabricksError;
use super::token_manager::{Mutation, SignIn, TokenManager};
use super::tokens::DatabricksTokens;
use crate::auth::EntropySource;
use crate::macros::{build, lut, methods, pub_enums, pub_structs};

/// One interactive login.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct LoginId(u64);

pub_structs! {
    #[derive(Clone, PartialEq, Eq)] pub struct LoginStart => "What the host needs to present the sign-in browser." {
        pub id: LoginId, pub authorization_url: String, pub callback_host: String, pub callback_path: String,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct PendingExchange => "A validated callback, ready to exchange." {
        pub id: LoginId, pub attempt: OAuthAttempt, pub authorization: AuthorizationResponse,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct LoginCommit => "Tokens to persist before the login succeeds." {
        pub id: LoginId, pub mutation: Mutation,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] struct Active { id: LoginId, attempt: OAuthAttempt, sign_in: SignIn, phase: Phase }
    #[derive(Debug, Default)] pub struct LoginManager => "The single-flight login state." { active: Option<Active>, next_id: u64 }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum BrowserOutcome => "How the sign-in browser finished." {
        Callback(Url), Cancelled, Unavailable, InProgress, Failed, MissingCallback,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] enum Phase { Browser, Exchanging, Committing(DatabricksTokens) }
}

impl fmt::Debug for LoginStart {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("LoginStart")
            .field("id", &self.id)
            .field("authorization_url", &"<redacted>")
            .field("callback_host", &self.callback_host)
            .field("callback_path", &self.callback_path)
            .finish()
    }
}

impl LoginManager {
    methods! {
        #[must_use] pub fn new() -> Self => "No login in flight." { Self::default() }
        #[must_use] pub const fn is_in_flight(&self) -> bool => "Whether a login is running." { self.active.is_some() }
        /// Starts a login for `workspace_url`.
        /// # Errors
        /// [`DatabricksError::LoginInProgress`] while another login runs; otherwise see [`OAuthAttempt::new`].
        pub fn start(&mut self, tokens: &mut TokenManager, workspace_url: &Url, configuration: &OAuthConfiguration, entropy: &dyn EntropySource) -> Result<LoginStart, DatabricksError> {
            if self.is_in_flight() { return Err(DatabricksError::LoginInProgress); }
            let attempt = OAuthAttempt::new(workspace_url, configuration, entropy)?;
            self.next_id = self.next_id.wrapping_add(1);
            let id = LoginId(self.next_id);
            let start = build! { LoginStart { id, authorization_url: attempt.authorization_url(), callback_host: configuration.callback_host().to_owned(), callback_path: configuration.callback_path().to_owned() } };
            let sign_in = tokens.begin_sign_in(attempt.scope());
            self.active = Some(build! { Active { id, attempt, sign_in, phase: Phase::Browser } });
            Ok(start)
        }
        fn end(&mut self, tokens: &mut TokenManager) -> Option<LoginId> {
            let active = self.active.take()?;
            tokens.end_sign_in(&active.sign_in);
            Some(active.id)
        }
        /// Applies the browser's outcome.
        /// # Errors
        /// [`DatabricksError::Cancelled`] when not waiting for the browser, or the mapped browser/callback error.
        pub fn browser_finished(&mut self, tokens: &mut TokenManager, id: LoginId, outcome: BrowserOutcome) -> Result<PendingExchange, DatabricksError> {
            let Some(active) = self.active.as_mut().filter(|a| a.id == id && a.phase == Phase::Browser) else { return Err(DatabricksError::Cancelled); };
            let validated = lut! { outcome;
                BrowserOutcome::Callback(url) => active.attempt.authorization_response(&url);
                BrowserOutcome::Cancelled => Err(DatabricksError::Cancelled);
                BrowserOutcome::Unavailable => Err(DatabricksError::BrowserUnavailable);
                BrowserOutcome::InProgress => Err(DatabricksError::LoginInProgress);
                BrowserOutcome::Failed => Err(DatabricksError::AuthenticationFailed);
                BrowserOutcome::MissingCallback => Err(DatabricksError::InvalidCallback);
            };
            lut! { validated;
                Ok(authorization) => { active.phase = Phase::Exchanging; Ok(build! { PendingExchange { id, attempt: active.attempt.clone(), authorization } }) };
                Err(error) => { self.end(tokens); Err(error) };
            }
        }
        /// Applies the exchange result and prepares the commit.
        /// # Errors
        /// [`DatabricksError::Cancelled`], exchange error, or [`DatabricksError::InvalidCredentialData`].
        pub fn exchange_finished(&mut self, tokens: &mut TokenManager, id: LoginId, result: Result<DatabricksTokens, DatabricksError>) -> Result<LoginCommit, DatabricksError> {
            let Some(active) = self.active.as_mut().filter(|a| a.id == id && a.phase == Phase::Exchanging) else { return Err(DatabricksError::Cancelled); };
            let committed = result.and_then(|s| Ok((s.clone(), tokens.save_signed_in(&active.sign_in, &s)?)));
            lut! { committed;
                Ok((signed_in, mutation)) => { active.phase = Phase::Committing(signed_in); Ok(build! { LoginCommit { id, mutation } }) };
                Err(error) => { self.end(tokens); Err(error) };
            }
        }
        /// Finishes the login once the commit's write was reported.
        /// # Errors
        /// The write's error, or [`DatabricksError::Cancelled`].
        pub fn commit_finished(&mut self, tokens: &mut TokenManager, id: LoginId, write: Result<(), DatabricksError>) -> Result<DatabricksTokens, DatabricksError> {
            let committed = match self.active.as_ref() {
                Some(Active { id: active, phase: Phase::Committing(c), .. }) if *active == id => c.clone(),
                _ => return Err(DatabricksError::Cancelled),
            };
            self.end(tokens);
            write.map(|()| committed)
        }
        pub fn cancel(&mut self, tokens: &mut TokenManager) -> Option<LoginId> => "Cancels the running login." { self.end(tokens) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::databricks::client::OAuthClient;
    use crate::auth::databricks::issuer::OAuthIssuer;
    use crate::auth::databricks::scope::CredentialScope;
    use crate::auth::databricks::test_support::{
        TOKEN_BODY, TokenHarness, config, discovery_body, scope, tokens, url,
    };
    use crate::auth::testing::{FixedEntropy, ScriptedTransport, WORKSPACE_DOMAIN};
    use crate::testing::{asserts, chk, eqs};
    use futures::executor::block_on;
    fn ws() -> String {
        format!("https://test-workspace.cloud.{WORKSPACE_DOMAIN}")
    }
    struct Login {
        harness: TokenHarness,
        mgr: LoginManager,
        entropy: FixedEntropy,
        tx: ScriptedTransport,
        cfg: OAuthConfiguration,
    }
    impl Login {
        methods! {
            fn new() -> Self { build! { Self { harness: TokenHarness::new(1_000_000), mgr: LoginManager::new(), entropy: FixedEntropy::counting(), tx: ScriptedTransport::new(), cfg: config() } } }
            fn start(&mut self, w: &str) -> Result<LoginStart, DatabricksError> { self.mgr.start(&mut self.harness.manager, &url(w), &self.cfg, &self.entropy) }
            fn cb(&self, st: &LoginStart, iss: Option<&str>) -> BrowserOutcome {
                let u = url(&st.authorization_url);
                let state = u.query_pairs().find(|(k, _)| k == "state").unwrap().1;
                let mut raw = format!("{}?state={state}&code=code", self.cfg.redirect_uri());
                if let Some(i) = iss { raw.push_str("&iss="); raw.push_str(i); }
                BrowserOutcome::Callback(url(&raw))
            }
            fn browser(&mut self, id: LoginId, out: BrowserOutcome) -> Result<PendingExchange, DatabricksError> { self.mgr.browser_finished(&mut self.harness.manager, id, out) }
            fn exchange(&mut self, p: &PendingExchange) -> Result<DatabricksTokens, DatabricksError> {
                let res = block_on(OAuthClient::new(&self.tx).exchange(&p.attempt, &p.authorization, self.harness.now_ms));
                self.finish(p.id, res)
            }
            fn finish(&mut self, id: LoginId, res: Result<DatabricksTokens, DatabricksError>) -> Result<DatabricksTokens, DatabricksError> {
                let c = self.mgr.exchange_finished(&mut self.harness.manager, id, res)?;
                let w = self.harness.perform(&c.mutation.write);
                let out = self.harness.manager.write_finished(c.mutation.write.id, w);
                self.mgr.commit_finished(&mut self.harness.manager, c.id, out.result)
            }
            fn scope(&self, w: &str) -> CredentialScope { CredentialScope::new(&url(w), &self.cfg).unwrap() }
            fn ok(&self, iss: &str) { self.tx.json(200, &discovery_body(iss)).json(200, TOKEN_BODY); }
        }
    }

    #[test]
    fn login_lifecycle_cancellation_and_guards() {
        use DatabricksError as E;
        let mut l = Login::new();
        let auth_origin = format!("https://authority-workspace.cloud.{WORKSPACE_DOMAIN}");
        let (auth, sel) = (
            format!("{auth_origin}/oidc"),
            format!("{}/omnigent?o=123", ws()),
        );
        l.ok(&auth);
        let st = l.start(&sel).unwrap();
        let in_flight = l.mgr.is_in_flight();
        let cb = l.cb(&st, Some(&auth));
        let pending = l.browser(st.id, cb.clone()).unwrap();
        let dup_cb = l.browser(st.id, cb);
        let signed = l.exchange(&pending).unwrap();
        let sc = l.scope(&ws());
        let orig = tokens("orig", "r", 3_000_000, None);
        l.harness.save(&sc, &orig).unwrap();
        let first = l.start(&ws()).unwrap();
        let busy = l.start(&ws());
        let cancel1 = l.mgr.cancel(&mut l.harness.manager);
        let kept_orig = l.harness.stored(&sc);
        let second = l.start(&ws()).unwrap();
        let stale_cb = l.cb(&first, None);
        let stale_err = l.browser(first.id, stale_cb);
        let cb2 = l.cb(&second, None);
        let p2 = l.browser(second.id, cb2).unwrap();
        let cancel2 = l.mgr.cancel(&mut l.harness.manager);
        let late_err = l.finish(p2.id, Ok(tokens("late", "late", 9_000_000, None)));
        let bad_cb = url("https://login.databricks.com/mobile-redirect?code=v&state=wrong");
        for (out, err) in [
            (BrowserOutcome::Callback(bad_cb), E::InvalidCallback),
            (BrowserOutcome::Failed, E::AuthenticationFailed),
            (BrowserOutcome::Unavailable, E::BrowserUnavailable),
            (BrowserOutcome::Cancelled, E::Cancelled),
        ] {
            let s = l.start(&ws()).unwrap();
            assert_eq!(l.browser(s.id, out), Err(err));
        }
        let s_iss = l.start(&ws()).unwrap();
        let bad_iss_cb = l.cb(&s_iss, Some("https://example.org/oidc"));
        let bad_iss = l.browser(s_iss.id, bad_iss_cb);
        let empty_tx = l.tx.take();
        l.harness.store.fail_set.set(true);
        l.ok(&format!("{}/oidc", ws()));
        let s_st = l.start(&ws()).unwrap();
        let cb_st = l.cb(&s_st, None);
        let p_st = l.browser(s_st.id, cb_st).unwrap();
        let store_err = l.exchange(&p_st);
        l.harness.store.fail_set.set(false);
        l.ok(&format!("{}/oidc", ws()));
        let s_race = l.start(&ws()).unwrap();
        let newer = tokens("new", "new-r", 9_000_000, None);
        let sign_in = l.harness.manager.begin_sign_in(&sc);
        l.harness.save_signed_in(&sign_in, &newer).unwrap();
        let cb_race = l.cb(&s_race, None);
        let p_race = l.browser(s_race.id, cb_race).unwrap();
        let race_err = l.exchange(&p_race);
        asserts! { in_flight; !format!("{st:?}").contains(&st.authorization_url); !l.mgr.is_in_flight(); }
        chk! { store_err => Err(E::Storage(_)); }
        eqs! {
            (dup_cb, signed.issuer.as_ref().map(OAuthIssuer::as_str)) => (Err(E::Cancelled), Some(auth.as_str()));
            (l.harness.stored(&l.scope(&sel)), l.harness.stored(&scope(&auth_origin))) => (Some(signed), None);
            (busy, cancel1, kept_orig, stale_err, cancel2, late_err) => (Err(E::LoginInProgress), Some(first.id), Some(orig), Err(E::Cancelled), Some(second.id), Err(E::Cancelled));
            (bad_iss, empty_tx.len(), race_err, l.harness.stored(&sc)) => (Err(E::InvalidIssuer), 0, Err(E::Cancelled), Some(newer));
        }
    }
}
