//! Workspace bootstrap, recovery, debug-fault, and sign-out lifecycle tests.

use std::collections::VecDeque;

use futures::executor::block_on;

use super::*;
use crate::auth::databricks::client::OAuthClient;
use crate::auth::databricks::test_support::{TOKEN_BODY, TokenHarness, config, tokens, url};
use crate::auth::databricks::token_manager::{LookupMode, is_usable};
use crate::auth::databricks::web_context::SESSION_COOKIE_NAME;
use crate::auth::testing::{ScriptedTransport, WORKSPACE_DOMAIN};

type Res<T> = Result<T, DatabricksError>;
type DbxErr = DatabricksError;
type Flow = WorkspaceBootstrap;
type Step = BootstrapStep;
type Fault = DebugFault;

const NOW: u64 = 1_000_000;
const CONNECT: ConnectionIntent = ConnectionIntent::Connect;
const RECOVER: ConnectionIntent = ConnectionIntent::Recover;

fn ws(path: &str) -> String {
    format!("https://workspace.{WORKSPACE_DOMAIN}{path}")
}

fn saved() -> DatabricksTokens {
    tokens("test-access", "test-refresh", 3_000_000, None)
}

fn cookie(page: &Url, value: &str) -> SessionCookie {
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

struct Env {
    ctx: WebContext,
    web_id: StoreIdentifier,
    cookies: Vec<SessionCookie>,
    cleared: bool,
    tokens: TokenHarness,
    sign_outs: SignOutTracker,
    transport: ScriptedTransport,
    login_calls: usize,
    session_calls: usize,
    fail_sessions: VecDeque<DbxErr>,
}

impl Env {
    fn new(raw: &str) -> Self {
        let ctx = WebContext::new(&url(raw), &config()).unwrap();
        let web_id = ctx.store_identifier();
        Self {
            ctx,
            web_id,
            cookies: Vec::new(),
            cleared: false,
            tokens: TokenHarness::new(NOW),
            sign_outs: SignOutTracker::new(),
            transport: ScriptedTransport::new(),
            login_calls: 0,
            session_calls: 0,
            fail_sessions: VecDeque::new(),
        }
    }

    fn put_saved(&self) {
        self.tokens.put(self.ctx.scope(), &saved());
    }

    fn stored(&self) -> Option<DatabricksTokens> {
        self.tokens.stored(self.ctx.scope())
    }

    fn fail(&mut self, status: u16) {
        self.fail_sessions.push_back(DbxErr::Rejected { status });
    }

    fn values(&self) -> Vec<&str> {
        self.cookies.iter().map(|ck| ck.value.as_str()).collect()
    }

    fn lookup(&mut self, sc: &CredentialScope, mode: &LookupMode) -> Res<Option<DatabricksTokens>> {
        let (tr, now) = (&self.transport, self.tokens.now_ms);
        self.tokens.complete_with(sc, mode, |tk| {
            let iss = tk.issuer.as_ref();
            block_on(OAuthClient::new(tr).refresh(&tk.scope, &tk.refresh_token, iss, now))
        })
    }

    fn sign_out(&mut self) -> Res<()> {
        match self.sign_outs.begin(&self.ctx, self.web_id)? {
            SignOutStart::AlreadyRunning => Ok(()),
            SignOutStart::Run { scope } => {
                let done = self.tokens.clear(&scope).map(|()| {
                    self.cleared = true;
                    self.cookies.clear();
                });
                self.sign_outs.finished(self.web_id, done)
            }
        }
    }

    fn advance(&mut self, flow: &mut Flow, step: Step) -> Res<Step> {
        match step {
            Step::FinishPendingSignOut => {
                let res = self.sign_out();
                flow.sign_out_finished(&self.sign_outs, res)
            }
            Step::LoadTokens { scope } => {
                let res = self.lookup(&scope, &LookupMode::Cached);
                flow.tokens_loaded(&self.sign_outs, res)
            }
            Step::ResetWebStore => {
                flow.check_active(&self.sign_outs)?;
                self.cleared = true;
                self.cookies.clear();
                flow.web_store_reset(&self.sign_outs, Ok(()))
            }
            Step::SignIn {
                workspace_url: ws_url,
                configuration: cfg,
            } => {
                self.login_calls += 1;
                assert_eq!(self.cookies, [], "old account data cleared before login");
                let tok = saved();
                let scope = CredentialScope::new(&ws_url, &cfg).unwrap();
                flow.signed_in(
                    &self.sign_outs,
                    self.tokens.save(&scope, &tok).map(|()| tok),
                )
            }
            Step::CreateSession { context, tokens } => {
                self.session_calls += 1;
                assert!(tokens.is_valid());
                let res = self.fail_sessions.pop_front().map_or_else(
                    || {
                        let ck = cookie(context.page_url(), "synthetic-session");
                        Ok(WorkspaceSession::for_context(&context, vec![ck]))
                    },
                    Err,
                );
                flow.session_created(&self.sign_outs, res)
            }
            Step::RefreshRejected { scope, tokens } => {
                let res = self.lookup(&scope, &LookupMode::Rejected(tokens));
                flow.refreshed(&self.sign_outs, res)
            }
            Step::CheckCredential { scope, tokens } => {
                let cur = self.tokens.is_current(&scope, &tokens);
                flow.credential_checked(&self.sign_outs, cur)
            }
            Step::InstallCookies { cookies, tokens } => {
                let cur = self.tokens.is_current(flow.context.scope(), &tokens);
                flow.install_allowed(&self.sign_outs, cur)?;
                for ck in &cookies {
                    self.cookies.retain(|old| !old.same_slot(ck));
                    self.cookies.push(ck.clone());
                }
                flow.cookies_installed(&self.sign_outs, Ok(self.cookies.clone()), NOW)
            }
            Step::Ready(session) => Ok(Step::Ready(session)),
        }
    }

    fn run(&mut self, intent: ConnectionIntent, page: Option<&Url>) -> Res<WorkspaceSession> {
        let (mut flow, step) = Flow::start(&self.ctx, self.web_id, intent, page, &self.sign_outs)?;
        self.resume(&mut flow, step)
    }

    fn until_session(&mut self) -> (Flow, Step) {
        let (mut flow, mut step) =
            Flow::start(&self.ctx, self.web_id, CONNECT, None, &self.sign_outs).unwrap();
        while !matches!(step, Step::CreateSession { .. }) {
            step = self.advance(&mut flow, step).unwrap();
        }
        (flow, step)
    }

    fn resume(&mut self, flow: &mut Flow, mut step: Step) -> Res<WorkspaceSession> {
        loop {
            match self.advance(flow, step)? {
                Step::Ready(session) => return Ok(session),
                next => step = next,
            }
        }
    }

    fn inject(&mut self, fault: Fault) -> Res<bool> {
        if let DebugFaultPlan::Credentials(cred) = fault.plan(&self.ctx, self.web_id)? {
            let Some(cur) = self.stored() else {
                return Ok(false);
            };
            self.tokens
                .save(self.ctx.scope(), &cred.apply(&cur, self.tokens.now_ms))?;
        } else {
            self.cookies.retain(|ck| ck.name != SESSION_COOKIE_NAME);
        }
        Ok(true)
    }
}

#[test]
fn connect_store_isolation_and_fail_closed_guards() {
    let url_123 = ws("/omnigent?o=123");
    let mut env = Env::new(&url_123);
    env.put_saved();
    env.cookies = vec![cookie(env.ctx.page_url(), "old")];
    let sess = env.run(CONNECT, None).unwrap();
    assert!(env.login_calls == 0 && env.session_calls == 1 && !env.cleared);
    assert!(sess.page_url == *env.ctx.page_url() && env.values() == ["synthetic-session"]);
    let mut env = Env::new(&url_123);
    env.fail(500);
    env.cookies = vec![cookie(env.ctx.page_url(), "old-account")];
    let mut other = Env::new(&ws("/omnigent?o=456"));
    other.cookies = vec![cookie(other.ctx.page_url(), "other")];
    assert_eq!(
        env.run(CONNECT, None),
        Err(DbxErr::Rejected { status: 500 })
    );
    assert!(env.cookies.is_empty() && other.values() == ["other"]);
    env.run(CONNECT, None).unwrap();
    assert_eq!(env.login_calls, 1);
    let mut env = Env::new(&url_123);
    env.tokens.store.fail_get.set(true);
    assert!(matches!(env.run(CONNECT, None), Err(DbxErr::Storage(_))));
    env.tokens.store.fail_get.set(false);
    let saved_id = env.web_id;
    env.web_id = other.ctx.store_identifier();
    assert_eq!(env.run(CONNECT, None), Err(DbxErr::WorkspaceChanged));
    assert!(env.login_calls == 0 && env.session_calls == 0);
    env.web_id = saved_id;
    env.put_saved();
    let (mut flow, step) = env.until_session();
    flow.cancel();
    assert_eq!(env.resume(&mut flow, step), Err(DbxErr::Cancelled));
    let (mut flow, step) = env.until_session();
    env.tokens.store.items.borrow_mut().clear();
    assert_eq!(env.resume(&mut flow, step), Err(DbxErr::CredentialsChanged));
    env.put_saved();
    let (mut flow, mut step) = env.until_session();
    step = env.advance(&mut flow, step).unwrap();
    step = env.advance(&mut flow, step).unwrap();
    assert!(matches!(step, Step::InstallCookies { .. }));
    let missing = flow.cookies_installed(&env.sign_outs, Ok(Vec::new()), NOW);
    assert_eq!(missing, Err(DbxErr::MissingCookie));
}

#[test]
fn recover_401_bounds_and_debug_faults() {
    let mut env = Env::new(&format!(
        "https://workspace.cloud.{WORKSPACE_DOMAIN}/omnigent"
    ));
    assert_eq!(
        env.run(RECOVER, None),
        Err(DbxErr::ReauthenticationRequired)
    );
    let page = url(&ws("/omnigent/c/abc?o=123#message"));
    env.put_saved();
    assert_eq!(env.run(RECOVER, Some(&page)).unwrap().page_url, page);
    let sel = format!("https://test-workspace.cloud.{WORKSPACE_DOMAIN}/omnigent?o=123");
    let mut env = Env::new(&sel);
    assert_eq!(env.inject(Fault::AccessToken), Ok(false));
    env.put_saved();
    env.transport.json(200, TOKEN_BODY);
    env.fail(401);
    env.run(RECOVER, None).unwrap();
    assert!(env.session_calls == 2 && env.login_calls == 0 && env.transport.take().len() == 1);
    env.transport.json(200, TOKEN_BODY);
    env.fail(401);
    env.fail(401);
    assert_eq!(
        env.run(RECOVER, None),
        Err(DbxErr::Rejected { status: 401 })
    );
    assert!(env.transport.take().len() == 1 && env.stored().is_some());
    env.put_saved();
    assert_eq!(env.inject(Fault::RejectedAccessToken), Ok(true));
    assert!(is_usable(&env.stored().unwrap(), NOW));
    env.put_saved();
    env.transport.json(200, TOKEN_BODY);
    assert_eq!(env.inject(Fault::AccessToken), Ok(true));
    env.run(RECOVER, None).unwrap();
    assert_eq!(env.login_calls, 0);
    env.transport.json(400, r#"{"error":"invalid_grant"}"#);
    assert_eq!(env.inject(Fault::RefreshToken), Ok(true));
    assert_eq!(
        env.run(RECOVER, None),
        Err(DbxErr::ReauthenticationRequired)
    );
    assert_eq!(env.stored(), None);
    let page = env.ctx.page_url();
    let mut theme = cookie(page, "dark");
    theme.name = "omnigent-theme".into();
    env.cookies = vec![cookie(page, "live"), theme];
    assert!(env.inject(Fault::SessionCookie) == Ok(true) && env.values() == ["dark"]);
}

#[test]
fn sign_out_isolation_retry_and_recovery_policy() {
    let mut env = Env::new(&ws("/omnigent?o=123"));
    let other = WebContext::new(&url(&ws("/omnigent?o=456")), &config()).unwrap();
    env.put_saved();
    env.tokens
        .put(other.scope(), &tokens("other", "r", 3_000_000, None));
    assert_eq!(
        env.sign_outs.begin(&env.ctx, other.store_identifier()),
        Err(DbxErr::WorkspaceChanged)
    );
    let (mut flow, step) = env.until_session();
    env.tokens.store.fail_delete.set(true);
    assert!(matches!(
        env.sign_out(),
        Err(DbxErr::SignOutIncomplete { .. })
    ));
    assert_eq!(env.resume(&mut flow, step), Err(DbxErr::CredentialsChanged));
    env.tokens.store.fail_delete.set(false);
    let markers = env.sign_outs.pending_markers();
    env.tokens = env.tokens.with_new_manager();
    env.sign_outs = SignOutTracker::restore(markers);
    assert_eq!(
        env.run(RECOVER, None),
        Err(DbxErr::ReauthenticationRequired)
    );
    assert!(!env.sign_outs.is_pending(env.web_id) && env.stored().is_none());
    assert_eq!(
        env.tokens
            .stored(other.scope())
            .unwrap()
            .access_token
            .expose(),
        "other"
    );
    assert!(stops_auto_opening(env.ctx.page_url().as_str(), &env.ctx));
    assert!(!stops_auto_opening(other.page_url().as_str(), &env.ctx));
    env.put_saved();
    let (mut flow, step) = env.until_session();
    env.sign_out().unwrap();
    env.put_saved();
    assert_eq!(env.resume(&mut flow, step), Err(DbxErr::CredentialsChanged));
    let mut policy = RecoveryPolicy::new();
    assert!(policy.begin(NOW) && !policy.begin(NOW + 120_000));
    policy.mark_ready();
    assert!(!policy.begin(NOW + 59_000) && policy.begin(NOW + 60_000));
    let rej = WorkspaceStatusAction::Fail(DbxErr::Rejected { status: 403 });
    assert_eq!(
        workspace_http_status_action(401),
        Some(WorkspaceStatusAction::Recover)
    );
    assert_eq!(workspace_http_status_action(403), Some(rej));
    assert!(workspace_http_status_action(500).is_none());
}
