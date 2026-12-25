//! Workspace bootstrap, recovery, debug-fault, and sign-out lifecycle tests.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::auth::databricks::client::OAuthClient;
use crate::auth::databricks::test_support::{TOKEN_BODY, TokenHarness, config, tokens, url};
use crate::auth::databricks::token_manager::{LookupMode, is_usable};
use crate::auth::databricks::web_context::SESSION_COOKIE_NAME;
use crate::auth::testing::{ScriptedTransport, WORKSPACE_DOMAIN};
use crate::testing::{asserts, chk, eqs};
use futures::executor::block_on;
use std::collections::VecDeque;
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
    fn values(&self) -> Vec<&str> {
        self.cookies.iter().map(|ck| ck.value.as_str()).collect()
    }
    fn lookup(&mut self, sc: &CredentialScope, mode: &LookupMode) -> Res<Option<DatabricksTokens>> {
        let (tr, now) = (&self.transport, self.tokens.now_ms);
        self.tokens.complete_with(sc, mode, |tk| {
            block_on(OAuthClient::new(tr).refresh(
                &tk.scope,
                &tk.refresh_token,
                tk.issuer.as_ref(),
                now,
            ))
        })
    }
    fn sign_out(&mut self) -> Res<()> {
        match self.sign_outs.begin(&self.ctx, self.web_id)? {
            SignOutStart::AlreadyRunning => Ok(()),
            SignOutStart::Run { scope } => {
                let done = self
                    .tokens
                    .clear(&scope)
                    .map(|()| (self.cleared, self.cookies) = (true, Vec::new()));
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
                (self.cleared, self.cookies) = (true, Vec::new());
                flow.web_store_reset(&self.sign_outs, Ok(()))
            }
            Step::SignIn {
                workspace_url: u,
                configuration: c,
            } => {
                self.login_calls += 1;
                assert_eq!(self.cookies.len(), 0);
                let (tok, scope) = (saved(), CredentialScope::new(&u, &c).unwrap());
                let res = self.tokens.save(&scope, &tok).map(|()| tok);
                flow.signed_in(&self.sign_outs, res)
            }
            Step::CreateSession { context, tokens } => {
                self.session_calls += 1;
                assert!(tokens.is_valid());
                let res = self.fail_sessions.pop_front().map_or_else(
                    || {
                        Ok(WorkspaceSession::for_context(
                            &context,
                            vec![cookie(context.page_url(), "synthetic-session")],
                        ))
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
fn connect_isolation_and_fail_closed_guards() {
    let url_123 = ws("/omnigent?o=123");
    let mut e1 = Env::new(&url_123);
    e1.put_saved();
    e1.cookies = vec![cookie(e1.ctx.page_url(), "old")];
    let sess = e1.run(CONNECT, None).unwrap();
    let mut e2 = Env::new(&url_123);
    e2.fail_sessions.push_back(DbxErr::Rejected { status: 500 });
    e2.cookies = vec![cookie(e2.ctx.page_url(), "old-account")];
    let r500 = e2.run(CONNECT, None);
    let empty_after_500 = e2.cookies.is_empty();
    e2.run(CONNECT, None).unwrap();
    let mut e3 = Env::new(&url_123);
    e3.tokens.store.fail_get.set(true);
    let store_err = e3.run(CONNECT, None);
    e3.tokens.store.fail_get.set(false);
    let saved_id = e3.web_id;
    e3.web_id = Env::new(&ws("/omnigent?o=456")).ctx.store_identifier();
    let ws_err = e3.run(CONNECT, None);
    e3.web_id = saved_id;
    e3.put_saved();
    let (mut f_c, s_c) = e3.until_session();
    f_c.cancel();
    let canc = e3.resume(&mut f_c, s_c);
    let (mut f_ch, s_ch) = e3.until_session();
    e3.tokens.store.items.borrow_mut().clear();
    let chg = e3.resume(&mut f_ch, s_ch);
    e3.put_saved();
    let (mut f_m, mut s_m) = e3.until_session();
    s_m = e3.advance(&mut f_m, s_m).unwrap();
    s_m = e3.advance(&mut f_m, s_m).unwrap();
    let miss = f_m.cookies_installed(&e3.sign_outs, Ok(Vec::new()), NOW);
    asserts! { !e1.cleared; empty_after_500; }
    chk! { store_err => Err(DbxErr::Storage(_)); s_m => Step::InstallCookies { .. }; }
    eqs! {
        (e1.login_calls, e1.session_calls, &sess.page_url, e1.values()) => (0, 1, e1.ctx.page_url(), vec!["synthetic-session"]);
        (r500, e2.login_calls, ws_err) => (Err(DbxErr::Rejected { status: 500 }), 1, Err(DbxErr::WorkspaceChanged));
        (canc, chg, miss) => (Err(DbxErr::Cancelled), Err(DbxErr::CredentialsChanged), Err(DbxErr::MissingCookie));
    }
}

#[test]
fn recover_401_bounds_debug_faults_and_sign_out() {
    let mut env = Env::new(&ws("/omnigent?o=123"));
    let (r_reauth, f_none) = (env.run(RECOVER, None), env.inject(Fault::AccessToken));
    env.put_saved();
    env.transport.json(200, TOKEN_BODY);
    env.fail_sessions
        .push_back(DbxErr::Rejected { status: 401 });
    let page = url(&ws("/omnigent/c/abc?o=123#message"));
    let rec_url = env.run(RECOVER, Some(&page)).unwrap().page_url;
    let (sc1, tr1) = (env.session_calls, env.transport.take().len());
    env.transport.json(200, TOKEN_BODY);
    env.fail_sessions.extend([
        DbxErr::Rejected { status: 401 },
        DbxErr::Rejected { status: 401 },
    ]);
    let r_401 = env.run(RECOVER, None);
    let (f_rej, usable) = (
        env.inject(Fault::RejectedAccessToken),
        is_usable(&env.stored().unwrap(), NOW),
    );
    env.transport.json(400, r#"{"error":"invalid_grant"}"#);
    let (fault_refresh, r_ref) = (env.inject(Fault::RefreshToken), env.run(RECOVER, None));
    let other = WebContext::new(&url(&ws("/omnigent?o=456")), &config()).unwrap();
    env.put_saved();
    env.tokens
        .put(other.scope(), &tokens("other", "r", 3_000_000, None));
    let (mut flow, step) = env.until_session();
    env.tokens.store.fail_delete.set(true);
    let (so_err, res_chg) = (env.sign_out(), env.resume(&mut flow, step));
    env.tokens.store.fail_delete.set(false);
    let markers = env.sign_outs.pending_markers();
    env.tokens = env.tokens.with_new_manager();
    env.sign_outs = SignOutTracker::restore(markers);
    let r_after = env.run(RECOVER, None);
    let mut policy = RecoveryPolicy::new();
    let (p1, p2) = (policy.begin(NOW), policy.begin(NOW + 120_000));
    policy.mark_ready();
    asserts! { usable; !env.sign_outs.is_pending(env.web_id); env.stored().is_none(); p1; !p2; !policy.begin(NOW + 59_000); policy.begin(NOW + 60_000); }
    chk! { so_err => Err(DbxErr::SignOutIncomplete { .. }); }
    eqs! {
        (r_reauth, f_none, rec_url, sc1, tr1) => (Err(DbxErr::ReauthenticationRequired), Ok(false), page, 2, 1);
        (r_401, f_rej, fault_refresh, r_ref) => (Err(DbxErr::Rejected { status: 401 }), Ok(true), Ok(true), Err(DbxErr::ReauthenticationRequired));
        (res_chg, r_after, env.tokens.stored(other.scope()).unwrap().access_token.expose(), workspace_http_status_action(401)) => (Err(DbxErr::CredentialsChanged), Err(DbxErr::ReauthenticationRequired), "other", Some(WorkspaceStatusAction::Recover));
    }
}
