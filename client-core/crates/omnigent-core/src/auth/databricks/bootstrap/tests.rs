//! Workspace bootstrap, recovery, debug-fault, and sign-out lifecycle tests.

use std::collections::VecDeque;

use futures::executor::block_on;

use super::*;
use crate::auth::databricks::client::OAuthClient;
use crate::auth::databricks::test_support::{TOKEN_BODY, TokenHarness, config, tokens, url};
use crate::auth::databricks::token_manager::{LookupMode, is_usable};
use crate::auth::databricks::web_context::SESSION_COOKIE_NAME;
use crate::auth::testing::{ScriptedTransport, WORKSPACE_DOMAIN};

const NOW: u64 = 1_000_000;

fn web_context(raw: &str) -> WebContext {
    WebContext::new(&url(raw), &config()).unwrap()
}

fn workspace(path: &str) -> String {
    format!("https://workspace.{WORKSPACE_DOMAIN}{path}")
}

fn saved_tokens() -> DatabricksTokens {
    tokens("test-access", "test-refresh", 3_000_000, None)
}

fn session_cookie(page: &Url, value: &str) -> SessionCookie {
    SessionCookie {
        name: SESSION_COOKIE_NAME.into(),
        value: value.into(),
        domain: page.host_str().unwrap().into(),
        path: "/".into(),
        secure: true,
        http_only: true,
        expires_at_ms: None,
    }
}

#[derive(Debug)]
struct FakeWebStore {
    identifier: StoreIdentifier,
    cookies: Vec<SessionCookie>,
    events: Vec<String>,
}

impl FakeWebStore {
    const fn new(identifier: StoreIdentifier) -> Self {
        Self {
            identifier,
            cookies: Vec::new(),
            events: Vec::new(),
        }
    }

    fn clear(&mut self) {
        self.events.push("clear".into());
        self.cookies.clear();
    }

    fn install(&mut self, cookies: &[SessionCookie]) {
        for cookie in cookies {
            self.events.push(format!("write:{}", cookie.value));
            self.cookies.retain(|existing| !existing.same_slot(cookie));
            self.cookies.push(cookie.clone());
        }
    }

    fn values(&self) -> Vec<String> {
        self.cookies.iter().map(|c| c.value.clone()).collect()
    }
}

struct Env {
    tokens: TokenHarness,
    sign_outs: SignOutTracker,
    transport: ScriptedTransport,
    login_calls: usize,
    session_calls: usize,
    session_failures: VecDeque<DatabricksError>,
    session_failure: Option<DatabricksError>,
}

impl Env {
    fn new() -> Self {
        Self {
            tokens: TokenHarness::new(NOW),
            sign_outs: SignOutTracker::new(),
            transport: ScriptedTransport::new(),
            login_calls: 0,
            session_calls: 0,
            session_failures: VecDeque::new(),
            session_failure: None,
        }
    }

    fn lookup(
        &mut self,
        scope: &CredentialScope,
        mode: &LookupMode,
    ) -> Result<Option<DatabricksTokens>, DatabricksError> {
        let transport = &self.transport;
        let now = self.tokens.now_ms;
        self.tokens.complete_with(scope, mode, |ticket| {
            block_on(OAuthClient::new(transport).refresh(
                &ticket.scope,
                &ticket.refresh_token,
                ticket.issuer.as_ref(),
                now,
            ))
        })
    }

    fn sign_out(
        &mut self,
        context: &WebContext,
        web: &mut FakeWebStore,
    ) -> Result<(), DatabricksError> {
        match self.sign_outs.begin(context, web.identifier)? {
            SignOutStart::AlreadyRunning => Ok(()),
            SignOutStart::Run { scope } => {
                let cleanup = self.tokens.clear(&scope).map(|()| web.clear());
                self.sign_outs.finished(web.identifier, cleanup)
            }
        }
    }

    fn advance(
        &mut self,
        flow: &mut WorkspaceBootstrap,
        web: &mut FakeWebStore,
        step: BootstrapStep,
    ) -> Result<BootstrapStep, DatabricksError> {
        match step {
            BootstrapStep::FinishPendingSignOut => {
                let result = self.sign_out(&flow.context.clone(), web);
                flow.sign_out_finished(&self.sign_outs, result)
            }
            BootstrapStep::LoadTokens { scope } => {
                let result = self.lookup(&scope, &LookupMode::Cached);
                flow.tokens_loaded(&self.sign_outs, result)
            }
            BootstrapStep::ResetWebStore => {
                flow.check_active(&self.sign_outs)?;
                web.clear();
                flow.web_store_reset(&self.sign_outs, Ok(()))
            }
            BootstrapStep::SignIn {
                workspace_url,
                configuration,
            } => {
                self.login_calls += 1;
                assert!(
                    web.cookies.is_empty(),
                    "old account data cleared before login"
                );
                let signed_in = saved_tokens();
                let scope = CredentialScope::new(&workspace_url, &configuration).unwrap();
                let result = self.tokens.save(&scope, &signed_in).map(|()| signed_in);
                flow.signed_in(&self.sign_outs, result)
            }
            BootstrapStep::CreateSession { context, tokens } => {
                let result = self.create_session(&context, &tokens);
                flow.session_created(&self.sign_outs, result)
            }
            BootstrapStep::RefreshRejected { scope, tokens } => {
                let result = self.lookup(&scope, &LookupMode::Rejected(tokens));
                flow.refreshed(&self.sign_outs, result)
            }
            BootstrapStep::CheckCredential { scope, tokens } => {
                let current = self.tokens.is_current(&scope, &tokens);
                flow.credential_checked(&self.sign_outs, current)
            }
            BootstrapStep::InstallCookies { cookies, tokens } => {
                let current = self.tokens.is_current(flow.context.scope(), &tokens);
                flow.install_allowed(&self.sign_outs, current)?;
                web.install(&cookies);
                flow.cookies_installed(&self.sign_outs, Ok(web.cookies.clone()), NOW)
            }
            BootstrapStep::Ready(session) => Ok(BootstrapStep::Ready(session)),
        }
    }

    fn create_session(
        &mut self,
        context: &WebContext,
        tokens: &DatabricksTokens,
    ) -> Result<WorkspaceSession, DatabricksError> {
        self.session_calls += 1;
        assert!(tokens.is_valid());
        if let Some(failure) = self
            .session_failures
            .pop_front()
            .or_else(|| self.session_failure.clone())
        {
            return Err(failure);
        }
        Ok(WorkspaceSession::for_context(
            context,
            vec![session_cookie(context.page_url(), "synthetic-session")],
        ))
    }

    fn prepare(
        &mut self,
        context: &WebContext,
        web: &mut FakeWebStore,
        intent: ConnectionIntent,
        page: Option<&Url>,
    ) -> Result<WorkspaceSession, DatabricksError> {
        let (mut flow, step) =
            WorkspaceBootstrap::start(context, web.identifier, intent, page, &self.sign_outs)?;
        self.resume(&mut flow, web, step)
    }

    fn until_session(
        &mut self,
        context: &WebContext,
        web: &mut FakeWebStore,
    ) -> (WorkspaceBootstrap, BootstrapStep) {
        let (mut flow, mut step) = WorkspaceBootstrap::start(
            context,
            web.identifier,
            ConnectionIntent::Connect,
            None,
            &self.sign_outs,
        )
        .unwrap();
        while !matches!(step, BootstrapStep::CreateSession { .. }) {
            step = self.advance(&mut flow, web, step).unwrap();
        }
        (flow, step)
    }

    fn resume(
        &mut self,
        flow: &mut WorkspaceBootstrap,
        web: &mut FakeWebStore,
        mut step: BootstrapStep,
    ) -> Result<WorkspaceSession, DatabricksError> {
        loop {
            step = match self.advance(flow, web, step)? {
                BootstrapStep::Ready(session) => return Ok(session),
                next => next,
            };
        }
    }

    fn inject(
        &mut self,
        fault: DebugFault,
        context: &WebContext,
        web: &mut FakeWebStore,
    ) -> Result<bool, DatabricksError> {
        if let DebugFaultPlan::Credentials(fault) = fault.plan(context, web.identifier)? {
            let Some(saved) = self.tokens.stored(context.scope()) else {
                return Ok(false);
            };
            self.tokens
                .save(context.scope(), &fault.apply(&saved, self.tokens.now_ms))?;
        } else {
            web.cookies.retain(|c| c.name != SESSION_COOKIE_NAME);
        }
        Ok(true)
    }
}

#[test]
fn cached_grant_skips_login_and_interactive_login_isolates_store() {
    let context = web_context(&workspace("/omnigent?o=123"));
    let mut env = Env::new();
    env.tokens.put(context.scope(), &saved_tokens());
    let mut web = FakeWebStore::new(context.store_identifier());
    web.cookies = vec![session_cookie(context.page_url(), "old")];
    let session = env
        .prepare(&context, &mut web, ConnectionIntent::Connect, None)
        .unwrap();
    assert_eq!((env.login_calls, env.session_calls), (0, 1));
    assert_eq!(&session.page_url, context.page_url());
    assert_eq!(web.values(), vec!["synthetic-session".to_owned()]);
    assert!(!web.events.contains(&"clear".to_owned()));

    // Interactive login resets only the selected store, even when session creation fails first.
    let mut env = Env::new();
    env.session_failure = Some(DatabricksError::Rejected { status: 500 });
    let mut web = FakeWebStore::new(context.store_identifier());
    web.cookies = vec![session_cookie(context.page_url(), "old-account")];
    let other_ctx = web_context(&workspace("/omnigent?o=456"));
    let mut other = FakeWebStore::new(other_ctx.store_identifier());
    other.cookies = vec![session_cookie(other_ctx.page_url(), "other")];
    assert_eq!(
        env.prepare(&context, &mut web, ConnectionIntent::Connect, None),
        Err(DatabricksError::Rejected { status: 500 })
    );
    assert!(web.cookies.is_empty() && other.values() == ["other"]);
    env.session_failure = None;
    env.prepare(&context, &mut web, ConnectionIntent::Connect, None)
        .unwrap();
    assert_eq!(env.login_calls, 1);
}

#[test]
fn storage_wrong_store_cancel_cleared_grant_and_missing_cookie_fail_closed() {
    let context = web_context(&workspace("/omnigent?o=123"));
    let other = web_context(&workspace("/omnigent?o=456"));
    let mut env = Env::new();
    let mut web = FakeWebStore::new(context.store_identifier());

    // Storage error and wrong store never fall back to interactive login.
    env.tokens.store.fail_get.set(true);
    assert!(matches!(
        env.prepare(&context, &mut web, ConnectionIntent::Connect, None),
        Err(DatabricksError::Storage(_))
    ));
    env.tokens.store.fail_get.set(false);
    let mut wrong = FakeWebStore::new(other.store_identifier());
    assert_eq!(
        env.prepare(&context, &mut wrong, ConnectionIntent::Connect, None),
        Err(DatabricksError::WorkspaceChanged)
    );
    assert_eq!((env.login_calls, env.session_calls), (0, 0));

    // Cancel or cleared grant mid-session discards late results and refuses cookie install.
    env.tokens.put(context.scope(), &saved_tokens());
    let (mut flow, step) = env.until_session(&context, &mut web);
    flow.cancel();
    assert_eq!(
        env.resume(&mut flow, &mut web, step),
        Err(DatabricksError::Cancelled)
    );

    let (mut flow, step) = env.until_session(&context, &mut web);
    env.tokens.store.items.borrow_mut().clear();
    assert_eq!(
        env.resume(&mut flow, &mut web, step),
        Err(DatabricksError::CredentialsChanged)
    );

    // Missing cookie after host installation fails closed.
    env.tokens.put(context.scope(), &saved_tokens());
    let (mut flow, mut step) = env.until_session(&context, &mut web);
    step = env.advance(&mut flow, &mut web, step).unwrap();
    step = env.advance(&mut flow, &mut web, step).unwrap();
    assert!(matches!(step, BootstrapStep::InstallCookies { .. }));
    assert_eq!(
        flow.cookies_installed(&env.sign_outs, Ok(Vec::new()), NOW),
        Err(DatabricksError::MissingCookie)
    );
}

#[test]
fn recover_preserves_page_refreshes_401_once_and_bounds_repeated_401() {
    let context = web_context(&format!(
        "https://workspace.cloud.{WORKSPACE_DOMAIN}/omnigent"
    ));
    let mut env = Env::new();
    let mut web = FakeWebStore::new(context.store_identifier());
    assert_eq!(
        env.prepare(&context, &mut web, ConnectionIntent::Recover, None),
        Err(DatabricksError::ReauthenticationRequired)
    );

    let page = url(&workspace("/omnigent/c/abc?o=123#message"));
    env.tokens.put(context.scope(), &saved_tokens());
    let recovered = env
        .prepare(&context, &mut web, ConnectionIntent::Recover, Some(&page))
        .unwrap();
    assert_eq!(recovered.page_url, page);

    // Single 401 refreshes once and retries; persistent 401 stops after 1 refresh and keeps grant.
    let selected = web_context(&format!(
        "https://test-workspace.cloud.{WORKSPACE_DOMAIN}/omnigent?o=123"
    ));
    let mut env = Env::new();
    env.tokens.put(selected.scope(), &saved_tokens());
    env.transport.json(200, TOKEN_BODY);
    env.session_failures
        .push_back(DatabricksError::Rejected { status: 401 });
    let mut web = FakeWebStore::new(selected.store_identifier());
    env.prepare(&selected, &mut web, ConnectionIntent::Recover, None)
        .unwrap();
    assert_eq!(
        (
            env.session_calls,
            env.login_calls,
            env.transport.take().len()
        ),
        (2, 0, 1)
    );

    env.transport.json(200, TOKEN_BODY);
    env.session_failure = Some(DatabricksError::Rejected { status: 401 });
    assert_eq!(
        env.prepare(&selected, &mut web, ConnectionIntent::Recover, None),
        Err(DatabricksError::Rejected { status: 401 })
    );
    assert_eq!(env.transport.take().len(), 1);
    assert!(env.tokens.stored(selected.scope()).is_some());
}

#[test]
fn debug_faults_isolate_target_field_and_drive_recovery_or_reauth() {
    let context = web_context(&format!(
        "https://test-workspace.cloud.{WORKSPACE_DOMAIN}/omnigent?o=123"
    ));
    let mut env = Env::new();
    let mut web = FakeWebStore::new(context.store_identifier());
    assert_eq!(
        env.inject(DebugFault::AccessToken, &context, &mut web),
        Ok(false)
    );

    env.tokens.put(context.scope(), &saved_tokens());
    assert_eq!(
        env.inject(DebugFault::RejectedAccessToken, &context, &mut web),
        Ok(true)
    );
    assert!(is_usable(&env.tokens.stored(context.scope()).unwrap(), NOW));

    // Access token fault recovers silently via refresh.
    env.tokens.put(context.scope(), &saved_tokens());
    env.transport.json(200, TOKEN_BODY);
    assert_eq!(
        env.inject(DebugFault::AccessToken, &context, &mut web),
        Ok(true)
    );
    env.prepare(&context, &mut web, ConnectionIntent::Recover, None)
        .unwrap();
    assert_eq!(env.login_calls, 0);

    // Refresh token fault with invalid_grant clears grant and requires reauth.
    env.transport.json(400, r#"{"error":"invalid_grant"}"#);
    assert_eq!(
        env.inject(DebugFault::RefreshToken, &context, &mut web),
        Ok(true)
    );
    assert_eq!(
        env.prepare(&context, &mut web, ConnectionIntent::Recover, None),
        Err(DatabricksError::ReauthenticationRequired)
    );
    assert_eq!(env.tokens.stored(context.scope()), None);

    // Session cookie fault strips only the session cookie.
    web.cookies = vec![session_cookie(context.page_url(), "live")];
    let mut theme = session_cookie(context.page_url(), "dark");
    theme.name = "omnigent-theme".into();
    web.cookies.push(theme);
    assert_eq!(
        env.inject(DebugFault::SessionCookie, &context, &mut web),
        Ok(true)
    );
    assert_eq!(web.values(), vec!["dark".to_owned()]);
}

#[test]
fn sign_out_isolates_context_retries_failed_delete_and_blocks_late_bootstrap() {
    let context = web_context(&workspace("/omnigent?o=123"));
    let other = web_context(&workspace("/omnigent?o=456"));
    let mut env = Env::new();
    env.tokens.put(context.scope(), &saved_tokens());
    env.tokens
        .put(other.scope(), &tokens("other", "r", 3_000_000, None));
    let mut web = FakeWebStore::new(context.store_identifier());
    assert!(matches!(
        env.sign_outs.begin(&context, other.store_identifier()),
        Err(DatabricksError::WorkspaceChanged)
    ));

    // Pending sign-out rejects late cookie bootstrap; failed delete persists marker across restart.
    let (mut flow, step) = env.until_session(&context, &mut web);
    env.tokens.store.fail_delete.set(true);
    assert!(matches!(
        env.sign_out(&context, &mut web),
        Err(DatabricksError::SignOutIncomplete { .. })
    ));
    assert_eq!(
        env.resume(&mut flow, &mut web, step),
        Err(DatabricksError::CredentialsChanged)
    );

    env.tokens.store.fail_delete.set(false);
    let markers = env.sign_outs.pending_markers();
    env.tokens = env.tokens.with_new_manager();
    env.sign_outs = SignOutTracker::restore(markers);
    assert_eq!(
        env.prepare(&context, &mut web, ConnectionIntent::Recover, None),
        Err(DatabricksError::ReauthenticationRequired)
    );
    assert!(!env.sign_outs.is_pending(web.identifier));
    assert_eq!(env.tokens.stored(context.scope()), None);
    assert_eq!(
        env.tokens
            .stored(other.scope())
            .unwrap()
            .access_token
            .expose(),
        "other"
    );
    assert!(stops_auto_opening(context.page_url().as_str(), &context));
    assert!(!stops_auto_opening(other.page_url().as_str(), &context));

    // Completed sign-out generation rejects late bootstrap even if credentials reappear.
    let original = saved_tokens();
    env.tokens.put(context.scope(), &original);
    let (mut flow, step) = env.until_session(&context, &mut web);
    env.sign_out(&context, &mut web).unwrap();
    env.tokens.put(context.scope(), &original);
    assert_eq!(
        env.resume(&mut flow, &mut web, step),
        Err(DatabricksError::CredentialsChanged)
    );
}

#[test]
fn recovery_policy_cooldown_and_workspace_http_status_actions() {
    let mut policy = RecoveryPolicy::new();
    assert!(policy.begin(NOW));
    assert!(!policy.begin(NOW + 120_000));
    policy.mark_ready();
    assert!(!policy.begin(NOW + 59_000));
    assert!(policy.begin(NOW + 60_000));

    assert_eq!(
        workspace_http_status_action(401),
        Some(WorkspaceStatusAction::Recover)
    );
    assert_eq!(
        workspace_http_status_action(403),
        Some(WorkspaceStatusAction::Fail(DatabricksError::Rejected {
            status: 403
        }))
    );
    assert_eq!(workspace_http_status_action(500), None);
}
