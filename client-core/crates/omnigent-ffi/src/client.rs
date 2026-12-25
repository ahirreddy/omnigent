//! [`ClientCore`]: the object Swift holds per server window.

use std::collections::HashMap;
use std::future::Future;
use std::sync::{Arc, Mutex, MutexGuard};

use futures::channel::mpsc::UnboundedSender;
use futures::future::AbortHandle;
use omnigent_core as core;
use omnigent_core::SessionError;
use omnigent_core::attachments::{UploadAttempt, UploadFile, UploadState};
use omnigent_core::auth::SecretString;
use omnigent_core::auth::account_creation::{self, AccountCreation};
use omnigent_core::auth::accounts::{self, AccountLoginOptions};
use omnigent_core::auth::endpoint::ServerEndpoint;
use omnigent_core::auth::errors::HostedAuthError;
use omnigent_core::auth::mode::AuthenticationMode as CoreMode;
use omnigent_core::auth::oidc::{self, OidcCredentials, OidcServer, OidcSignInAttempt};
use omnigent_core::auth::pkce::PkcePair;
use omnigent_core::auth::ticket::{self, BrowserLogin, PollStatus};
use omnigent_core::demo::DemoTransport;
use omnigent_core::http::HttpTransport as _;

use crate::cache_driver::SavedMsg;
use crate::connection::{self, HostConfig, RecentManifest, Resolved};
use crate::databricks::DatabricksAuth;
use crate::decisions::{DecisionCard, DecisionResponse};
use crate::engine::{Bridge, Engine, Link, Listeners, Msg, SignInContext, Transports, View, lock};
use crate::errors::{AuthFailure, CoreError, OidcErrorKind};
use crate::events::{
    BrowserLoginInfo, ConnectedServer, ConnectionPhase, CoreEvent, CoreListener, ErrorScope,
    OidcChallenge,
};
use crate::host::{
    Clock, EntropySource, EventStreamTransport, ForeignEntropy, ForeignHttp, ForeignStore,
    HttpRequest, HttpResponse, HttpTransport, Scheduler, SecureStore, TransportError,
    WebSocketTransport,
};
use crate::list_driver::ListMsg;
use crate::macros::{debug_name, export_impl, ffi_enums, ffi_records, session_methods, u64_of};
use crate::message_cache::{CacheFailureScope, MessageCache};
use crate::runtime::{CoreTransport, Host, Sessions, abort_opt, post};
use crate::sessions::ProjectSummary;
use crate::stream_driver::HistoryMsg;

pub use omnigent_core::auth::account_creation::invite_token as invite_token_from_link;
pub use omnigent_core::paired_workspace::PairedRequestKind;
pub use omnigent_core::{AuthMode, ServerDiscovery};

ffi_records! {
    [Clone, PartialEq, Eq]
    pub struct MessageSent {
        queued: bool, item_id: Option<String>, pending_id: Option<String>, draft: String,
    }
    [Clone, PartialEq]
    pub struct DraftAttachment {
        id: u64, filename: String, media_type: String, byte_count: u64, is_image: bool,
        status: UploadStatus,
    }
    [Clone, PartialEq, Eq]
    pub struct AttachmentPreview { data: Vec<u8>, file_extension: String }
    [Clone, PartialEq]
    pub struct AttachmentDraft { items: Vec<DraftAttachment>, selection_error: Option<String> }
}

ffi_enums! {
    [Clone, PartialEq]
    pub enum UploadStatus {
        Staged, Uploading { progress: f64 }, Uploaded { file_id: String },
        Failed { message: String }, Uncertain { message: String },
    }
}

impl From<&core::attachments::DraftItem> for DraftAttachment {
    fn from(item: &core::attachments::DraftItem) -> Self {
        let f = item.file();
        Self {
            id: item.id().get(),
            filename: f.filename().to_owned(),
            media_type: f.media_type().to_owned(),
            byte_count: u64_of(f.data().len()),
            is_image: f.is_image(),
            status: match item.state() {
                UploadState::Staged => UploadStatus::Staged,
                UploadState::Uploading { progress } => UploadStatus::Uploading {
                    progress: *progress,
                },
                UploadState::Uploaded(a) => UploadStatus::Uploaded {
                    file_id: a.id.clone(),
                },
                UploadState::Failed(e) => UploadStatus::Failed {
                    message: e.to_string(),
                },
                UploadState::Uncertain(e) => UploadStatus::Uncertain {
                    message: e.to_string(),
                },
            },
        }
    }
}

impl From<core::attachments::AttachmentDraft> for AttachmentDraft {
    fn from(draft: core::attachments::AttachmentDraft) -> Self {
        Self {
            items: draft.items().iter().map(Into::into).collect(),
            selection_error: draft.selection_error().map(str::to_owned),
        }
    }
}

#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait AttachmentTransport: Send + Sync {
    async fn send_upload(
        &self,
        request: HttpRequest,
        progress: Arc<AttachmentProgress>,
    ) -> Result<HttpResponse, TransportError>;
}

#[derive(Debug, uniffi::Object)]
pub struct AttachmentProgress {
    sessions: Arc<Sessions>,
    attempt: UploadAttempt,
}

export_impl!(AttachmentProgress {
    fn report(fraction: f64) -> bool => |this|
        this.sessions.report_attachment_progress(&this.attempt, fraction);
});

pub(crate) const RENEWAL_RETRY_MS: u64 = 60_000;

#[derive(Default)]
pub(crate) struct AuthState {
    pub(crate) generation: u64,
    pub(crate) resolved: Option<Resolved>,
    pub(crate) connected_user: Option<String>,
    pub(crate) paired_account: Option<String>,
    expected_user: Option<String>,
    attempts: HashMap<u64, OidcSignInAttempt>,
    next_attempt: u64,
    browser_ticket: u64,
    pub(crate) renewal: Option<AbortHandle>,
    recent_manifest: Option<RecentManifest>,
    pub(crate) admin_view_off: bool,
}

pub(crate) struct Inner {
    pub(crate) host: Host,
    config: HostConfig,
    pub(crate) transport: CoreTransport,
    store: Option<ForeignStore>,
    entropy: Option<ForeignEntropy>,
    pub(crate) sessions: Arc<Sessions>,
    listeners: Arc<Listeners>,
    tx: UnboundedSender<Msg>,
    oidc: Option<OidcCredentials<CoreTransport, ForeignStore>>,
    pub(crate) databricks: Option<Arc<DatabricksAuth>>,
    pub(crate) sockets: Option<Arc<dyn WebSocketTransport>>,
    demo: Option<Arc<DemoTransport>>,
    pub(crate) auth: Mutex<AuthState>,
    cache: Option<Arc<MessageCache>>,
}

#[derive(uniffi::Object)]
pub struct ClientCore {
    pub(crate) inner: Arc<Inner>,
}

debug_name!(ClientCore);

impl Drop for ClientCore {
    fn drop(&mut self) {
        self.inner.begin_generation();
        post(&self.inner.tx, Msg::Shutdown);
    }
}

fn demo_only_error() -> CoreError {
    CoreError::invalid_state("Sign-in is not available in the offline demo.")
}

impl Inner {
    pub(crate) fn post(&self, message: Msg) {
        post(&self.tx, message);
    }
    pub(crate) fn store(&self) -> Result<&ForeignStore, CoreError> {
        self.store.as_ref().ok_or_else(demo_only_error)
    }
    pub(crate) fn entropy(&self) -> Result<&ForeignEntropy, CoreError> {
        self.entropy.as_ref().ok_or_else(demo_only_error)
    }
    fn oidc(&self) -> Result<&OidcCredentials<CoreTransport, ForeignStore>, CoreError> {
        self.oidc.as_ref().ok_or_else(demo_only_error)
    }
    pub(crate) fn random_bytes(&self, len: usize) -> Result<Vec<u8>, CoreError> {
        core::auth::EntropySource::random_bytes(self.entropy()?, len).map_err(CoreError::from)
    }
    pub(crate) fn multipart_boundary(&self) -> Result<String, CoreError> {
        Ok(format!(
            "omnigent-{}",
            core::auth::pkce::base64url(&self.random_bytes(16)?)
        ))
    }
    pub(crate) fn upload_boundary(&self, item_id: u64) -> Result<String, CoreError> {
        if self.entropy.is_none() {
            return Ok(format!("omnigent-demo-{item_id}"));
        }
        self.multipart_boundary()
    }
    pub(crate) fn emit_connection_error(&self, error: impl Into<CoreError>) {
        self.post(Msg::Emit(CoreEvent::Error {
            scope: ErrorScope::Connection,
            error: error.into(),
        }));
    }
    pub(crate) fn disconnect_and_require_sign_in(&self, resolved: &Resolved, error: CoreError) {
        self.post(Msg::Disconnected(ConnectionPhase::Disconnected));
        self.sessions.disconnect();
        self.sign_in_required(resolved, Some(error));
    }

    fn direct_auth(&self) -> Result<MutexGuard<'_, AuthState>, CoreError> {
        let auth = lock(&self.auth);
        if auth.paired_account.is_some() {
            return Err(CoreError::invalid_state(
                "Reconnect through the paired Mac.",
            ));
        }
        Ok(auth)
    }

    fn begin_generation(&self) -> u64 {
        self.advance_generation(lock(&self.auth))
    }

    pub(crate) fn advance_generation(&self, mut auth: MutexGuard<'_, AuthState>) -> u64 {
        auth.generation = auth.generation.wrapping_add(1);
        auth.attempts.clear();
        auth.connected_user = None;
        abort_opt(&mut auth.renewal);
        let generation = auth.generation;
        drop(auth);
        if let Some(db) = &self.databricks {
            db.reset_login();
        }
        generation
    }

    pub(crate) fn check_generation(&self, generation: u64) -> Result<(), CoreError> {
        if lock(&self.auth).generation == generation {
            Ok(())
        } else {
            Err(CoreError::invalid_state(
                "A newer connect or sign-out replaced this one.",
            ))
        }
    }

    pub(crate) fn resolved(&self) -> Result<Resolved, CoreError> {
        lock(&self.auth)
            .resolved
            .clone()
            .ok_or_else(|| CoreError::invalid_state("Connect to a server before signing in."))
    }

    fn sign_in_context(&self, resolved: &Resolved) -> SignInContext {
        SignInContext {
            base_url: resolved.endpoint.base_url().to_owned(),
            server_name: resolved.discovery.server_name.clone(),
            mode: resolved.mode.clone(),
            methods: connection::sign_in_methods(resolved, &self.config),
        }
    }

    pub(crate) fn sign_in_required(
        &self,
        resolved: &Resolved,
        reason: Option<CoreError>,
    ) -> ConnectionPhase {
        let c = self.sign_in_context(resolved);
        let phase = ConnectionPhase::SignInRequired {
            base_url: c.base_url,
            server_name: c.server_name,
            mode: c.mode,
            methods: c.methods,
            reason,
        };
        self.post(Msg::Phase(phase.clone()));
        phase
    }

    pub(crate) fn require_sign_in_err(
        &self,
        resolved: &Resolved,
        error: impl Into<CoreError>,
    ) -> CoreError {
        let error = error.into();
        self.sign_in_required(resolved, Some(error.clone()));
        error
    }

    fn saved_endpoint(&self, server_url: &str) -> Option<String> {
        let (cache, server) = (
            self.cache.as_ref()?,
            core::message_cache::server_key(server_url)?,
        );
        cache
            .read_endpoint(&server)
            .map_err(|e| {
                self.post(Msg::Saved(SavedMsg::Failed(
                    CacheFailureScope::Connection,
                    e,
                )));
            })
            .ok()
            .flatten()
    }

    pub(crate) fn fail(&self, server_url: &str, error: CoreError) -> CoreError {
        if error.is_unreachable() {
            let expected = lock(&self.auth).expected_user.clone();
            self.post(Msg::Saved(SavedMsg::Unreachable(
                server_url.to_owned(),
                expected,
            )));
        }
        self.post(Msg::Phase(ConnectionPhase::Failed {
            server_url: server_url.to_owned(),
            error: error.clone(),
        }));
        error
    }

    pub(crate) async fn establish(
        &self,
        generation: u64,
        resolved: &Resolved,
        bearer: Option<SecretString>,
        expected_user_id: Option<String>,
    ) -> Result<ConnectedServer, CoreError> {
        let base_url = resolved.endpoint.base_url().to_owned();
        self.post(Msg::Phase(ConnectionPhase::Connecting {
            base_url: base_url.clone(),
        }));
        let info = resolved.recent_info(self.host.now_ms());
        let res = self
            .sessions
            .connect_knowing(
                resolved.endpoint.clone(),
                bearer.clone(),
                expected_user_id,
                info,
            )
            .await;
        self.check_generation(generation)?;
        let server = match res {
            Ok(server) => server,
            Err(error) => {
                let error = CoreError::from(error);
                if error.requires_sign_in() && resolved.mode != CoreMode::LocalSingleUser {
                    return Err(self.require_sign_in_err(resolved, error));
                }
                return Err(self.fail(&base_url, error));
            }
        };
        let connected = ConnectedServer {
            base_url: server.base_url.clone(),
            server_name: resolved.discovery.server_name.clone(),
            account_id: server.scope.account_id(),
            user_id: server.user_id.clone(),
            mode: resolved.mode.clone(),
        };
        {
            let mut auth = lock(&self.auth);
            auth.connected_user = Some(server.user_id);
            auth.browser_ticket = auth.browser_ticket.wrapping_add(1);
        }
        self.post(Msg::Connected(
            Link {
                endpoint: resolved.endpoint.clone(),
                bearer,
            },
            connected.clone(),
            Some(self.sign_in_context(resolved)),
        ));
        Ok(connected)
    }

    async fn connect(
        self: &Arc<Self>,
        server_url: &str,
        expected_user_id: Option<String>,
    ) -> Result<ConnectionPhase, CoreError> {
        let generation = self.advance_generation(self.direct_auth()?);
        lock(&self.auth).expected_user.clone_from(&expected_user_id);
        self.post(Msg::Disconnected(ConnectionPhase::Discovering {
            server_url: server_url.to_owned(),
        }));
        self.post(Msg::Saved(SavedMsg::Connecting(
            server_url.to_owned(),
            expected_user_id.clone(),
        )));
        self.sessions.disconnect();
        if self.demo.is_some() {
            return self.connect_demo(generation).await;
        }
        let recent = lock(&self.auth).recent_manifest.take();
        let saved_base = self.saved_endpoint(server_url);
        let resolved = match connection::resolve(
            &self.transport,
            server_url,
            self.config.url_policy,
            recent,
            self.host.clock.as_ref(),
        )
        .await
        {
            Ok(r) => r,
            Err(e) => {
                self.check_generation(generation)?;
                return Err(self.fail(server_url, e));
            }
        };
        let admin_view = !lock(&self.auth).admin_view_off;
        let resolved = Resolved {
            endpoint: resolved.endpoint.with_admin_view(admin_view),
            ..resolved
        };
        self.check_generation(generation)?;
        if saved_base.as_deref() != Some(resolved.endpoint.base_url())
            && let (Some(cache), Some(server)) = (
                self.cache.as_ref(),
                core::message_cache::server_key(server_url),
            )
        {
            cache.save_endpoint(&server, resolved.endpoint.base_url(), self.host.unix_ms());
        }
        lock(&self.auth).resolved = Some(resolved.clone());
        match &resolved.mode {
            CoreMode::LocalSingleUser => self
                .establish(generation, &resolved, None, None)
                .await
                .map(|server| ConnectionPhase::Connected { server }),
            CoreMode::Accounts => {
                self.connect_accounts(generation, &resolved, expected_user_id)
                    .await
            }
            CoreMode::Oidc => {
                self.connect_oidc(generation, &resolved, expected_user_id)
                    .await
            }
            CoreMode::Proxy if resolved.databricks_workspace.is_some() => {
                self.connect_databricks(generation, &resolved, expected_user_id)
                    .await
            }
            CoreMode::Proxy | CoreMode::Unsupported { .. } => Err(self.fail(
                resolved.endpoint.base_url(),
                HostedAuthError::UnsupportedAuthentication.into(),
            )),
        }
    }

    async fn connect_accounts(
        &self,
        generation: u64,
        resolved: &Resolved,
        expected_user_id: Option<String>,
    ) -> Result<ConnectionPhase, CoreError> {
        let Some(user_id) = expected_user_id else {
            return Ok(self.sign_in_required(resolved, None));
        };
        let scope = resolved.endpoint.identity_scope(&user_id);
        let loaded = accounts::load_credential(self.store()?, &scope, self.host.unix_ms()).await;
        self.check_generation(generation)?;
        match loaded {
            Ok(Some(c)) => self
                .establish(generation, resolved, Some(c.token), Some(user_id))
                .await
                .map(|server| ConnectionPhase::Connected { server }),
            Ok(None) => Ok(self.sign_in_required(resolved, None)),
            Err(e) => Ok(self.sign_in_required(resolved, Some(e.into()))),
        }
    }

    async fn connect_oidc(
        self: &Arc<Self>,
        generation: u64,
        resolved: &Resolved,
        expected_user_id: Option<String>,
    ) -> Result<ConnectionPhase, CoreError> {
        let server = OidcServer::new(resolved.endpoint.base_url())?;
        let stored = self.oidc()?.has_stored_grant(&server).await;
        self.check_generation(generation)?;
        match stored {
            Ok(true) => {}
            Ok(false) => return Ok(self.sign_in_required(resolved, None)),
            Err(e) => return Ok(self.sign_in_required(resolved, Some(e.into()))),
        }
        let refreshed = self.oidc()?.refresh(&server, self.host.unix_ms()).await;
        self.check_generation(generation)?;
        match refreshed {
            Ok(session) => {
                let connected = self
                    .establish(
                        generation,
                        resolved,
                        Some(session.token.clone()),
                        expected_user_id,
                    )
                    .await?;
                self.schedule_renewal(generation, resolved, &server, &session);
                Ok(ConnectionPhase::Connected { server: connected })
            }
            Err(e) if e.is_network_failure() => {
                Err(self.fail(resolved.endpoint.base_url(), e.into()))
            }
            Err(e) => Ok(self.sign_in_required(resolved, Some(e.into()))),
        }
    }

    async fn connect_demo(&self, generation: u64) -> Result<ConnectionPhase, CoreError> {
        let endpoint = core::demo::demo_endpoint()?;
        let resolved = Resolved {
            discovery: ServerDiscovery {
                base_url: endpoint.base_url().to_owned(),
                server_name: Some("Offline demo".to_owned()),
                server_version: None,
                min_client_version: None,
                auth_mode: Some(AuthMode::None),
                native_redirect_uris: Vec::new(),
            },
            endpoint,
            mode: CoreMode::LocalSingleUser,
            manifest_auth: None,
            databricks_workspace: None,
            needs_setup: false,
            info: None,
        };
        lock(&self.auth).resolved = Some(resolved.clone());
        self.establish(generation, &resolved, None, None)
            .await
            .map(|server| ConnectionPhase::Connected { server })
    }

    pub(crate) fn schedule_renewal_task<F>(
        self: &Arc<Self>,
        generation: u64,
        delay_ms: u64,
        work: impl FnOnce(Arc<Self>) -> F + Send + 'static,
    ) where
        F: Future<Output = ()> + Send + 'static,
    {
        let inner = Arc::clone(self);
        let timer = self.host.after(delay_ms, move || {
            let host = inner.host.clone();
            host.spawn(work(inner));
        });
        let mut auth = lock(&self.auth);
        if auth.generation == generation {
            if let Some(prev) = auth.renewal.replace(timer) {
                prev.abort();
            }
        } else {
            timer.abort();
        }
    }

    fn schedule_renewal_after(
        self: &Arc<Self>,
        generation: u64,
        delay_ms: u64,
        resolved: Resolved,
        server: OidcServer,
    ) {
        self.schedule_renewal_task(generation, delay_ms, move |inner| {
            inner.renew(generation, resolved, server)
        });
    }

    fn schedule_renewal(
        self: &Arc<Self>,
        generation: u64,
        resolved: &Resolved,
        server: &OidcServer,
        session: &oidc::OidcSession,
    ) {
        if let Some(delay) = session.renewal_delay_ms(self.host.unix_ms()) {
            self.schedule_renewal_after(generation, delay, resolved.clone(), server.clone());
        }
    }

    async fn renew(self: Arc<Self>, generation: u64, resolved: Resolved, server: OidcServer) {
        if self.check_generation(generation).is_err() {
            return;
        }
        let Ok(oidc) = self.oidc() else { return };
        let refreshed = oidc.refresh(&server, self.host.unix_ms()).await;
        if self.check_generation(generation).is_err() {
            return;
        }
        match refreshed {
            Ok(session) => {
                if self
                    .rotate_credential(
                        generation,
                        &resolved,
                        session.token.clone(),
                        session.expires_at_ms,
                    )
                    .await
                {
                    self.schedule_renewal(generation, &resolved, &server, &session);
                }
            }
            Err(error) => {
                let dead = matches!(
                    error.failure(),
                    AuthFailure::Expired | AuthFailure::EndedByServer | AuthFailure::SignInRequired
                );
                if dead {
                    self.disconnect_and_require_sign_in(&resolved, error.into());
                } else {
                    self.emit_connection_error(error);
                    self.schedule_renewal_after(generation, RENEWAL_RETRY_MS, resolved, server);
                }
            }
        }
    }

    pub(crate) async fn rotate_credential(
        &self,
        generation: u64,
        resolved: &Resolved,
        bearer: SecretString,
        expires_at_ms: Option<u64>,
    ) -> bool {
        if self.check_generation(generation).is_err() {
            return false;
        }
        match self.sessions.rotate_bearer(bearer.clone()) {
            Ok(()) => {
                self.post(Msg::BearerRotated(bearer, expires_at_ms));
                true
            }
            Err(SessionError::NotConnected) => {
                let user = lock(&self.auth).connected_user.clone();
                self.post(Msg::Disconnected(ConnectionPhase::Connecting {
                    base_url: resolved.endpoint.base_url().to_owned(),
                }));
                self.establish(generation, resolved, Some(bearer), user)
                    .await
                    .map_err(|e| self.emit_connection_error(e))
                    .is_ok()
            }
            Err(error) => {
                self.emit_connection_error(error);
                false
            }
        }
    }

    fn ticket_is_current(&self, generation: u64, ticket_id: u64) -> bool {
        let auth = lock(&self.auth);
        auth.generation == generation && auth.browser_ticket == ticket_id
    }

    async fn save_credential(
        &self,
        resolved: &Resolved,
        credential: &accounts::AccountCredential,
    ) -> Result<(), CoreError> {
        accounts::save_credential(
            self.store()?,
            &resolved.endpoint,
            credential,
            self.host.unix_ms(),
        )
        .await
        .map(|_| ())
        .map_err(CoreError::from)
    }

    async fn poll_browser_login(
        self: Arc<Self>,
        generation: u64,
        ticket_id: u64,
        resolved: Resolved,
        login: BrowserLogin,
    ) {
        loop {
            self.host.scheduler.sleep(ticket::POLL_INTERVAL_MS).await;
            if !self.ticket_is_current(generation, ticket_id) {
                return;
            }
            let now = self.host.unix_ms();
            if now >= login.expires_at_ms {
                self.sign_in_required(
                    &resolved,
                    Some(HostedAuthError::BrowserLoginExpired { reason: None }.into()),
                );
                return;
            }
            let status = match ticket::poll_request(&resolved.endpoint, &login, now) {
                Ok(req) => self
                    .transport
                    .send(req)
                    .await
                    .map_err(HostedAuthError::Transport)
                    .and_then(|r| ticket::poll_status_from_response(&login, &r)),
                Err(e) => Err(e),
            };
            if !self.ticket_is_current(generation, ticket_id) {
                return;
            }
            match status {
                Ok(PollStatus::Pending) => {}
                Ok(PollStatus::Complete(cred)) => {
                    if let Err(e) = self.save_credential(&resolved, &cred).await {
                        self.emit_connection_error(e);
                    }
                    let user = Some(cred.user_id.clone());
                    if let Err(e) = self
                        .establish(generation, &resolved, Some(cred.token), user)
                        .await
                    {
                        self.emit_connection_error(e);
                    }
                    return;
                }
                Err(e) if ticket::should_keep_polling(&e) => self.emit_connection_error(e),
                Err(e) => {
                    self.sign_in_required(&resolved, Some(e.into()));
                    return;
                }
            }
        }
    }

    fn draft_item(
        &self,
        session_id: &str,
        item_id: u64,
    ) -> Result<core::attachments::DraftItemId, CoreError> {
        self.sessions
            .attachment_draft(session_id)?
            .items()
            .iter()
            .map(core::attachments::DraftItem::id)
            .find(|id| id.get() == item_id)
            .ok_or_else(|| SessionError::Draft(core::attachments::DraftError::UnknownItem).into())
    }

    fn begin_paired_generation(&self, account_id: &str) -> Result<u64, CoreError> {
        let mut auth = lock(&self.auth);
        if matches!(self.transport, CoreTransport::Demo(_))
            || auth
                .paired_account
                .as_deref()
                .map_or(auth.generation != 0, |a| a != account_id)
        {
            return Err(CoreError::invalid_state(
                "Open a dedicated connection for this paired workspace.",
            ));
        }
        auth.paired_account = Some(account_id.to_owned());
        Ok(self.advance_generation(auth))
    }

    async fn attach_paired(&self, server: ConnectedServer) -> Result<ConnectedServer, CoreError> {
        let endpoint = ServerEndpoint::new(&server.base_url)?;
        if endpoint.base_url() != server.base_url
            || server.user_id.trim().is_empty()
            || server.user_id.chars().any(char::is_control)
            || endpoint.identity_scope(&server.user_id).account_id() != server.account_id
            || matches!(server.mode, CoreMode::Unsupported { .. })
        {
            return Err(CoreError::invalid_state(
                "The paired workspace identity is invalid.",
            ));
        }
        let generation = self.begin_paired_generation(&server.account_id)?;
        self.post(Msg::Disconnected(ConnectionPhase::Connecting {
            base_url: server.base_url.clone(),
        }));
        let res = self
            .sessions
            .connect_paired_workspace(
                endpoint.clone(),
                server.user_id.clone(),
                server.mode == CoreMode::LocalSingleUser,
            )
            .await;
        // Check and publish under the same lock so a later disconnect wins.
        let auth = lock(&self.auth);
        if auth.generation != generation {
            return Err(CoreError::invalid_state(
                "The paired workspace connection was replaced.",
            ));
        }
        let confirmed = res.map_err(|e| {
            let error = CoreError::from(e);
            self.post(Msg::Phase(ConnectionPhase::Failed {
                server_url: server.base_url.clone(),
                error: error.clone(),
            }));
            error
        })?;
        let connected = ConnectedServer {
            account_id: confirmed.scope.account_id(),
            user_id: confirmed.user_id,
            base_url: confirmed.base_url,
            ..server
        };
        self.post(Msg::Connected(
            Link {
                endpoint,
                bearer: None,
            },
            connected.clone(),
            None,
        ));
        drop(auth);
        Ok(connected)
    }
}

export_impl!(ClientCore {
    #[allow(
        clippy::too_many_arguments,
        reason = "one argument per host trait keeps the Swift initializer explicit"
    )]
    new fn new(
        http: Arc<dyn HttpTransport>, streams: Arc<dyn EventStreamTransport>,
        sockets: Arc<dyn WebSocketTransport>, clock: Arc<dyn Clock>,
        scheduler: Arc<dyn Scheduler>, secure_store: Arc<dyn SecureStore>,
        entropy: Arc<dyn EntropySource>, config: HostConfig,
    ) -> Result<Arc<Self>, CoreError> => {
        let entropy = ForeignEntropy(entropy);
        let seed = entropy.seed()?;
        let transport = CoreTransport::Foreign(ForeignHttp(http));
        let store = ForeignStore(secure_store);
        let oidc = OidcCredentials::new(transport.clone(), store.clone());
        let databricks = config.databricks.as_ref().map(|s| Arc::new(DatabricksAuth::new(s)));
        Ok(Self::build(
            Host { clock, scheduler }, config, transport,
            Transports { streams: Some(streams), sockets: Some(sockets), demo: None },
            Some(store), Some(entropy), Some(oidc), databricks, seed,
        ))
    };
    new fn new_demo(clock: Arc<dyn Clock>, scheduler: Arc<dyn Scheduler>) -> Result<Arc<Self>, CoreError> => {
        let demo = Arc::new(DemoTransport::sample().map_err(|e| CoreError::Decode { message: format!("offline sample: {e}") })?);
        demo.set_now(i64::try_from(clock.unix_time_ms() / 1_000).unwrap_or(i64::MAX));
        Ok(Self::build(
            Host { clock, scheduler },
            HostConfig {
                url_policy: connection::UrlPolicy::Development,
                oidc_redirect: connection::OidcRedirect::None,
                databricks: None, cache_directory: None, timezone: None,
            },
            CoreTransport::Demo(Arc::clone(&demo)),
            Transports { streams: None, sockets: None, demo: Some(demo) },
            None, None, None, None, 0x5eed,
        ))
    };
});

session_methods! {
    fn subscribe(listener: Arc<dyn CoreListener>) -> u64 => raw |this| this.inner.listeners.add(listener);
    fn needs_account_setup() -> bool => raw |this| lock(&this.inner.auth)
        .resolved
        .as_ref()
        .is_some_and(|r| r.mode == CoreMode::Accounts && r.needs_setup);
    fn begin_oidc_sign_in(redirect_uri: String) -> Result<OidcChallenge> => raw |this| {
        let inner = &this.inner;
        let resolved = inner.resolved()?;
        let server = OidcServer::new(resolved.endpoint.base_url())?;
        if !resolved.manifest_auth.as_ref().is_some_and(|a| a.accepts_native_redirect(&redirect_uri)) {
            return Err(core::auth::errors::OidcError::RedirectNotAccepted { host: server.host().to_owned() }.into());
        }
        let attempt = oidc::begin_sign_in(&server, &redirect_uri, inner.entropy()?)?;
        let mut ch = OidcChallenge {
            attempt_id: 0,
            authorize_url: attempt.authorize_url().to_owned(),
            callback_scheme: attempt.redirect().scheme().to_owned(),
            redirect_uri: attempt.redirect().as_str().to_owned(),
        };
        let mut auth = lock(&inner.auth);
        auth.next_attempt = auth.next_attempt.wrapping_add(1);
        ch.attempt_id = auth.next_attempt;
        auth.attempts.insert(ch.attempt_id, attempt);
        drop(auth);
        inner.post(Msg::Phase(ConnectionPhase::SigningIn { base_url: resolved.endpoint.base_url().to_owned() }));
        Ok(ch)
    };
    async fn complete_oidc_sign_in(attempt_id: u64, callback_url: String) -> ConnectedServer => raw |this| {
        let inner = &this.inner;
        let (generation, attempt) = {
            let mut auth = lock(&inner.auth);
            let attempt = auth.attempts.remove(&attempt_id)
                .ok_or_else(|| CoreError::invalid_state("This sign-in is no longer in progress."))?;
            (auth.generation, attempt)
        };
        let resolved = inner.resolved()?;
        let res = inner.oidc()?.complete_sign_in(&attempt, &callback_url, inner.host.unix_ms()).await;
        inner.check_generation(generation)?;
        let signed_in = res.map_err(|e| inner.require_sign_in_err(&resolved, e))?;
        if let Some(error) = signed_in.stale_grant_error {
            inner.emit_connection_error(error);
        }
        let connected = inner.establish(generation, &resolved, Some(signed_in.session.token.clone()), signed_in.user_id).await?;
        inner.schedule_renewal(generation, &resolved, attempt.server(), &signed_in.session);
        Ok(connected)
    };
    fn cancel_oidc_sign_in(attempt_id: u64) -> () => raw |this| {
        if lock(&this.inner.auth).attempts.remove(&attempt_id).is_some()
            && let Ok(resolved) = this.inner.resolved()
        {
            this.inner.sign_in_required(&resolved, None);
        }
    };
    async fn begin_browser_login() -> BrowserLoginInfo => raw |this| {
        let inner = &this.inner;
        let generation = lock(&inner.auth).generation;
        let resolved = inner.resolved()?;
        let pkce = PkcePair::generate(inner.entropy()?)?;
        let resp = inner.transport.send(ticket::ticket_request(&resolved.endpoint, &pkce.challenge)?).await?;
        inner.check_generation(generation)?;
        let login = ticket::browser_login_from_response(&resolved.endpoint, &resp, pkce.verifier, inner.host.unix_ms())?;
        let info = BrowserLoginInfo {
            login_url: login.login_url.clone(), user_code: login.user_code.clone(), expires_at_ms: login.expires_at_ms,
        };
        inner.post(Msg::Phase(ConnectionPhase::AwaitingBrowserLogin {
            base_url: resolved.endpoint.base_url().to_owned(), login: info.clone(),
        }));
        let ticket_id = {
            let mut auth = lock(&inner.auth);
            auth.browser_ticket = auth.browser_ticket.wrapping_add(1);
            auth.browser_ticket
        };
        inner.host.spawn(Arc::clone(inner).poll_browser_login(generation, ticket_id, resolved, login));
        Ok(info)
    };
    async fn sign_out() -> () => raw |this| {
        let inner = &this.inner;
        if lock(&inner.auth).paired_account.is_some() {
            this.disconnect();
            return Ok(());
        }
        inner.post(Msg::Saved(SavedMsg::ForgetAccount));
        let resolved = inner.resolved()?;
        let user = lock(&inner.auth).connected_user.clone();
        let generation = inner.begin_generation();
        inner.post(Msg::Disconnected(ConnectionPhase::Disconnected));
        inner.sessions.disconnect();
        let res = match &resolved.mode {
            CoreMode::Oidc => {
                let report = inner.oidc()?.sign_out(&OidcServer::new(resolved.endpoint.base_url())?).await;
                if let Some(core::auth::errors::RevokeOutcome::Failed(cause)) = &report.revocation {
                    inner.emit_connection_error(CoreError::Oidc {
                        kind: OidcErrorKind::Network, failure: AuthFailure::Transport,
                        message: format!("The server could not revoke the sign-in: {cause:?}"),
                    });
                }
                if let Some(e) = report.load_error { inner.emit_connection_error(e); }
                report.delete_error.map_or(Ok(()), |e| Err(e.into()))
            }
            CoreMode::Accounts => match user {
                Some(u) => accounts::remove_credential(inner.store()?, &resolved.endpoint.identity_scope(&u)).await.map_err(CoreError::from),
                None => Ok(()),
            },
            CoreMode::Proxy if resolved.databricks_workspace.is_some() => inner.forget_databricks_grant(&resolved).await,
            CoreMode::LocalSingleUser | CoreMode::Proxy | CoreMode::Unsupported { .. } => Ok(()),
        };
        if inner.check_generation(generation).is_ok() {
            inner.sign_in_required(&resolved, None);
        }
        res
    };
    fn disconnect() -> () => raw |this| {
        this.inner.begin_generation();
        this.inner.post(Msg::Disconnected(ConnectionPhase::Disconnected));
        this.inner.sessions.disconnect();
    };
    fn add_attachment(session_id: String, filename: String, media_type: Option<String>, data: Vec<u8>) -> Result<u64> => raw |this| {
        let file = UploadFile::under(&filename, media_type.as_deref(), data, &this.sessions().attachment_policy())?;
        Ok(this.sessions().add_attachment(&session_id, file)?.get())
    };
    fn remove_attachment(session_id: String, item_id: u64) -> Result<()> => raw |this| {
        let item = this.inner.draft_item(&session_id, item_id)?;
        Ok(this.sessions().remove_attachment(&session_id, item)?)
    };
    fn paired_workspace_generation(account_id: String) -> Result<u64> => raw |this| {
        this.require_non_demo()?;
        Ok(this.sessions().paired_workspace_generation(&account_id)?)
    };
    fn prepare_paired_workspace_request(
        account_id: String, generation: u64, kind: PairedRequestKind, request: HttpRequest,
    ) -> Result<HttpRequest> => raw |this| {
        this.require_non_demo()?;
        Ok(this.sessions().prepare_paired_workspace_request(&account_id, generation, kind, request)?)
    };
    fn shutdown() -> () => raw |this| {
        this.inner.begin_generation();
        this.inner.post(Msg::Shutdown);
    };
    async fn discover_server(server_url: String) -> ServerDiscovery => raw |this| {
        drop(this.inner.direct_auth()?);
        let (url, discovery) = connection::discover(&this.inner.transport, &server_url, this.inner.config.url_policy).await?;
        lock(&this.inner.auth).recent_manifest = Some(RecentManifest {
            url, discovery: discovery.clone(), read_at_ms: this.inner.host.now_ms(),
        });
        Ok(discovery)
    };
    async fn connect(server_url: String, expected_user_id: Option<String>) -> ConnectionPhase => raw |this| {
        let answer = this.inner.connect(&server_url, expected_user_id).await;
        this.events_published().await;
        answer
    };
    async fn sign_in_with_password(username: String, password: String) -> ConnectedServer => raw |this|
        this.password_flow(PasswordFlow::SignIn, username, password).await;
    async fn create_first_admin(username: String, password: String) -> ConnectedServer => raw |this|
        this.password_flow(PasswordFlow::Create(AccountCreation::FirstAdmin), username, password).await;
    async fn register_account(invite: String, username: String, password: String) -> ConnectedServer => raw |this|
        this.password_flow(PasswordFlow::Create(AccountCreation::Invited { invite }), username, password).await;
    async fn pending_decisions(session_id: String) -> Vec<DecisionCard> => raw |this|
        Ok(this.sessions().pending_decisions(&session_id).await?.into_iter().map(|d| DecisionCard::from_core(d, false)).collect());
    async fn attachment_preview(session_id: String, reference: String) -> AttachmentPreview => raw |this| {
        let p = this.sessions().attachment_preview(&session_id, &reference).await?;
        Ok(AttachmentPreview { data: p.data, file_extension: p.file_extension.to_owned() })
    };
    async fn upload_attachment(session_id: String, item_id: u64) -> () => raw |this|
        this.upload_staged(&session_id, item_id, false).await;
    async fn upload_first_attachment(session_id: String, item_id: u64) -> () => raw |this|
        this.upload_staged(&session_id, item_id, true).await;
    async fn transfer_attachment(
        session_id: String, item_id: u64, first_message: bool, transport: Arc<dyn AttachmentTransport>,
    ) -> () => raw |this| {
        let (item, boundary) = this.prepare_upload(&session_id, item_id)?;
        let sessions = &this.inner.sessions;
        sessions.upload_attachment_using(&session_id, item, &boundary, !first_message, |req, attempt| {
            let progress = Arc::new(AttachmentProgress { sessions: Arc::clone(sessions), attempt });
            async move { transport.send_upload(req, progress).await }
        }).await.map(|_| ()).map_err(CoreError::from)
    };
    async fn connect_paired_workspace(server: ConnectedServer) -> ConnectedServer => raw |this| {
        let res = this.inner.attach_paired(server).await;
        this.events_published().await;
        res
    };
}

session_methods! {
    post forget_saved_server(server_url: String) => Msg::Saved(SavedMsg::ForgetServer(server_url));
    post refresh_sessions() => Msg::List(ListMsg::Refresh);
    post load_more_sessions() => Msg::List(ListMsg::LoadMore);
    post set_sidebar_shows_archived(shown: bool) => Msg::List(ListMsg::ShowArchived(shown));
    post set_open_project_folders(folder_ids: Vec<String>)
        => Msg::List(ListMsg::OpenFolders(folder_ids.into_iter().collect()));
    post load_project_folder(project: ProjectSummary, next: bool)
        => Msg::List(ListMsg::LoadFolder(project, next));
    post open_session(session_id: String) => Msg::Open(session_id);
    post load_older_history(session_id: String) => Msg::History(HistoryMsg::Load(session_id));
    post close_session(session_id: String) => Msg::Close(session_id);
    post foreground() => Msg::Foreground;
    post set_view(active_session_id: Option<String>, window_focused: bool)
        => Msg::View(View { active_session_id, focused: window_focused });
    post set_notifications_allowed(allowed: bool) => Msg::NotificationsAllowed(allowed);
    fwd interrupt(session_id: String = r) -> ();
    async fn resolve_decision(session_id: String, decision_id: String, response: DecisionResponse) -> ()
        => |s| async move { s.resolve_decision(&session_id, &decision_id, &response.into()).await };
    fn composer_text(session_id: String) -> Result<String> => |s| s.composer_text(&session_id);
    fn update_composer(session_id: String, text: String) -> Result<()> => |s| s.update_composer(&session_id, &text);
    fn attachment_draft(session_id: String) -> Result<AttachmentDraft> => |s| s.attachment_draft(&session_id).map(Into::into);
    fn acknowledge_uncertain_send(session_id: String) -> Result<bool> => |s| s.acknowledge_uncertain_send(&session_id);
    fn is_send_blocked(session_id: String) -> Result<bool> => |s| s.is_send_blocked(&session_id);
}

enum PasswordFlow {
    SignIn,
    Create(AccountCreation),
}

impl ClientCore {
    async fn password_flow(
        &self,
        flow: PasswordFlow,
        username: String,
        password: String,
    ) -> Result<ConnectedServer, CoreError> {
        let inner = &self.inner;
        let generation = lock(&inner.auth).generation;
        let resolved = inner.resolved()?;
        if resolved.mode != CoreMode::Accounts {
            return Err(HostedAuthError::UnsupportedAuthentication.into());
        }
        inner.post(Msg::Phase(ConnectionPhase::SigningIn {
            base_url: resolved.endpoint.base_url().to_owned(),
        }));
        let password = SecretString::new(password);
        let req = match &flow {
            PasswordFlow::SignIn => accounts::login_request(
                &resolved.endpoint,
                &username,
                &password,
                AccountLoginOptions {
                    issue_refresh: false,
                },
            ),
            PasswordFlow::Create(c) => {
                account_creation::creation_request(&resolved.endpoint, c, &username, &password)
            }
        }?;
        let resp = inner.transport.send(req).await;
        inner.check_generation(generation)?;
        let cred = resp
            .map_err(HostedAuthError::from)
            .and_then(|r| {
                match flow {
                    PasswordFlow::SignIn => core::auth::mode::check_json_response(&r, false)?,
                    PasswordFlow::Create(_) => account_creation::check_creation_response(&r)?,
                }
                accounts::credential_from_login(&r.body, inner.host.unix_ms())
            })
            .map_err(|e| inner.require_sign_in_err(&resolved, e))?;
        if let Err(error) = inner.save_credential(&resolved, &cred).await {
            if inner.check_generation(generation).is_ok() {
                inner.sign_in_required(&resolved, Some(error.clone()));
            }
            return Err(error);
        }
        inner.check_generation(generation)?;
        let user = Some(cred.user_id.clone());
        inner
            .establish(generation, &resolved, Some(cred.token), user)
            .await
    }

    pub(crate) fn sessions(&self) -> &Sessions {
        &self.inner.sessions
    }
    pub(crate) fn unix_ms(&self) -> u64 {
        self.inner.host.unix_ms()
    }
    pub(crate) fn post(&self, message: Msg) {
        self.inner.post(message);
    }
    pub(crate) fn is_demo(&self) -> bool {
        self.inner.demo.is_some()
    }
    fn require_non_demo(&self) -> Result<(), CoreError> {
        if self.is_demo() {
            Err(CoreError::invalid_state(
                "Sharing needs a connected server.",
            ))
        } else {
            Ok(())
        }
    }

    fn prepare_upload(
        &self,
        session_id: &str,
        item_id: u64,
    ) -> Result<(core::attachments::DraftItemId, String), CoreError> {
        Ok((
            self.inner.draft_item(session_id, item_id)?,
            self.inner.upload_boundary(item_id)?,
        ))
    }

    async fn upload_staged(
        &self,
        session_id: &str,
        item_id: u64,
        first_message: bool,
    ) -> Result<(), CoreError> {
        let (item, boundary) = self.prepare_upload(session_id, item_id)?;
        let res = if first_message {
            self.sessions()
                .upload_first_attachment(session_id, item, &boundary)
                .await
        } else {
            self.sessions()
                .upload_attachment(session_id, item, &boundary)
                .await
        };
        res.map(|_| ()).map_err(CoreError::from)
    }

    pub(crate) async fn finish_send(
        &self,
        result: Result<core::events::MessageSent, SessionError>,
    ) -> Result<MessageSent, CoreError> {
        self.events_published().await;
        let sent = result?;
        if self.is_demo() {
            self.post(Msg::DemoKick);
        }
        Ok(sent.into())
    }

    #[allow(clippy::too_many_arguments, reason = "internal assembly of every part")]
    fn build(
        host: Host,
        config: HostConfig,
        transport: CoreTransport,
        transports: Transports,
        store: Option<ForeignStore>,
        entropy: Option<ForeignEntropy>,
        oidc: Option<OidcCredentials<CoreTransport, ForeignStore>>,
        databricks: Option<Arc<DatabricksAuth>>,
        seed: u64,
    ) -> Arc<Self> {
        let sessions = Arc::new(
            Sessions::new(
                transport.clone(),
                core::CoreConfig {
                    allows_insecure_http: config.url_policy == connection::UrlPolicy::Development,
                },
            )
            .with_submission_seed(seed),
        );
        sessions.set_timezone(config.timezone.as_deref());
        let listeners = Arc::new(Listeners::default());
        let (demo, sockets) = (transports.demo.clone(), transports.sockets.clone());
        let (mut engine, rx) = Engine::new(
            host.clone(),
            transports,
            Arc::clone(&sessions),
            Arc::clone(&listeners),
            seed,
        );
        let tx = engine.sender();
        let cache = config
            .cache_directory
            .as_ref()
            .filter(|_| demo.is_none())
            .map(|dir| Arc::new(MessageCache::new(dir, tx.clone())));
        engine.cache.clone_from(&cache);
        sessions.subscribe(Arc::new(Bridge(tx.clone())));
        host.spawn(engine.run(rx));
        Arc::new(Self {
            inner: Arc::new(Inner {
                host,
                config,
                transport,
                store,
                entropy,
                sessions,
                listeners,
                tx,
                oidc,
                databricks,
                sockets,
                demo,
                auth: Mutex::new(AuthState::default()),
                cache,
            }),
        })
    }

    #[cfg(test)]
    pub(crate) fn unsubscribe(&self, id: u64) -> bool {
        self.inner.listeners.remove(id)
    }

    #[cfg(test)]
    pub(crate) fn flush_message_cache(&self) {
        if let Some(cache) = &self.inner.cache {
            cache.flush();
        }
    }
}

#[cfg(test)]
#[path = "client_tests.rs"]
mod tests;
