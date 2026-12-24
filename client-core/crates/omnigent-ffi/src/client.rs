//! [`ClientCore`]: the object Swift holds per server window.

use std::collections::HashMap;
use std::fmt;
use std::sync::{Arc, Mutex, MutexGuard};

use futures::channel::mpsc::UnboundedSender;
use futures::future::AbortHandle;
use omnigent_core as core;
use omnigent_core::SessionError;
use omnigent_core::attachments::{UploadAttempt, UploadFile, UploadState};
use omnigent_core::auth::account_creation::{self, AccountCreation};
use omnigent_core::auth::accounts::{self, AccountLoginOptions};
use omnigent_core::auth::endpoint::ServerEndpoint;
use omnigent_core::auth::errors::HostedAuthError;
use omnigent_core::auth::mode::AuthenticationMode as CoreMode;
use omnigent_core::auth::oidc::{self, OidcCredentials, OidcServer, OidcSignInAttempt};
use omnigent_core::auth::pkce::PkcePair;
use omnigent_core::auth::ticket::{self, BrowserLogin, PollStatus};
use omnigent_core::auth::{SecretString, SecureStoreKey};
use omnigent_core::demo::DemoTransport;
use omnigent_core::http::HttpTransport as _;

use crate::cache_driver::SavedMsg;
use crate::connection::{self, HostConfig, RecentManifest, Resolved};
use crate::databricks::DatabricksAuth;
use crate::decisions::{DecisionCard, DecisionResponse};
use crate::engine::{Bridge, Engine, Link, Listeners, Msg, SignInContext, Transports, View, lock};
use crate::errors::CoreError;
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
use crate::macros::{debug_name, export_fns, ffi_records, session_methods};
use crate::message_cache::{CacheFailureScope, MessageCache};
use crate::runtime::{CoreTransport, Host, Sessions, post};
use crate::sessions::ProjectSummary;
use crate::stream_driver::HistoryMsg;

pub use omnigent_core::auth::account_creation::invite_token as invite_token_from_link;
pub use omnigent_core::paired_workspace::PairedRequestKind;
pub use omnigent_core::{AuthMode, ServerDiscovery};

ffi_records! {
    /// A sent message and the composer text to show after it.
    [Clone, PartialEq, Eq]
    pub struct MessageSent {
        queued: bool,
        item_id: Option<String>,
        pending_id: Option<String>,
        draft: String,
    }
    /// One staged file.
    [Clone, PartialEq]
    pub struct DraftAttachment {
        id: u64,
        filename: String,
        media_type: String,
        byte_count: u64,
        is_image: bool,
        status: UploadStatus,
    }
    /// A message attachment's bytes, for an inline preview.
    [Clone, PartialEq, Eq]
    pub struct AttachmentPreview {
        data: Vec<u8>,
        file_extension: String,
    }
    /// A session's composer attachments.
    [Clone, PartialEq]
    pub struct AttachmentDraft {
        items: Vec<DraftAttachment>,
        selection_error: Option<String>,
    }
}

/// Where one staged file's upload stands.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror upload state")]
pub enum UploadStatus {
    Staged,
    Uploading { progress: f64 },
    Uploaded { file_id: String },
    Failed { message: String },
    Uncertain { message: String },
}

impl From<&core::attachments::DraftItem> for DraftAttachment {
    fn from(item: &core::attachments::DraftItem) -> Self {
        Self {
            id: item.id().get(),
            filename: item.file().filename().to_owned(),
            media_type: item.file().media_type().to_owned(),
            byte_count: u64::try_from(item.file().data().len()).unwrap_or(u64::MAX),
            is_image: item.file().is_image(),
            status: match item.state() {
                UploadState::Staged => UploadStatus::Staged,
                UploadState::Uploading { progress } => UploadStatus::Uploading {
                    progress: *progress,
                },
                UploadState::Uploaded(attachment) => UploadStatus::Uploaded {
                    file_id: attachment.id.clone(),
                },
                UploadState::Failed(error) => UploadStatus::Failed {
                    message: error.to_string(),
                },
                UploadState::Uncertain(error) => UploadStatus::Uncertain {
                    message: error.to_string(),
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

/// One platform request, owned by the composer for cancellation.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait AttachmentTransport: Send + Sync {
    /// Sends the multipart body and reports its byte progress.
    async fn send_upload(
        &self,
        request: HttpRequest,
        progress: Arc<AttachmentProgress>,
    ) -> Result<HttpResponse, TransportError>;
}

/// Progress sink scoped to one attempt at uploading one attachment.
#[derive(Debug, uniffi::Object)]
pub struct AttachmentProgress {
    sessions: Arc<Sessions>,
    attempt: UploadAttempt,
}

#[uniffi::export]
impl AttachmentProgress {
    /// Records a fraction between zero and one. Late callbacks from older attempts are ignored.
    pub fn report(&self, fraction: f64) -> bool {
        self.sessions
            .report_attachment_progress(&self.attempt, fraction)
    }
}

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

/// The client core for one server connection. Safe to share across threads.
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

fn superseded() -> CoreError {
    CoreError::invalid_state("A newer connect or sign-out replaced this one.")
}

fn sample_failed(error: impl fmt::Display) -> CoreError {
    CoreError::Decode {
        message: format!("offline sample: {error}"),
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

    pub(crate) fn upload_boundary(&self, item_id: u64) -> Result<String, CoreError> {
        let Some(entropy) = self.entropy.as_ref() else {
            return Ok(format!("omnigent-demo-{item_id}"));
        };
        let bytes =
            core::auth::EntropySource::random_bytes(entropy, 16).map_err(CoreError::from)?;
        Ok(format!("omnigent-{}", core::auth::pkce::base64url(&bytes)))
    }

    fn oidc(&self) -> Result<&OidcCredentials<CoreTransport, ForeignStore>, CoreError> {
        self.oidc.as_ref().ok_or_else(demo_only_error)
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
        if let Some(renewal) = auth.renewal.take() {
            renewal.abort();
        }
        let generation = auth.generation;
        drop(auth);
        if let Some(databricks) = &self.databricks {
            databricks.reset_login();
        }
        generation
    }

    pub(crate) fn check_generation(&self, generation: u64) -> Result<(), CoreError> {
        if lock(&self.auth).generation == generation {
            Ok(())
        } else {
            Err(superseded())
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
        let context = self.sign_in_context(resolved);
        let phase = ConnectionPhase::SignInRequired {
            base_url: context.base_url,
            server_name: context.server_name,
            mode: context.mode,
            methods: context.methods,
            reason,
        };
        self.post(Msg::Phase(phase.clone()));
        phase
    }

    fn saved_endpoint(&self, server_url: &str) -> Option<String> {
        let cache = self.cache.as_ref()?;
        let server = core::message_cache::server_key(server_url)?;
        match cache.read_endpoint(&server) {
            Ok(base_url) => base_url,
            Err(error) => {
                self.post(Msg::Saved(SavedMsg::Failed {
                    failure: CacheFailureScope::Connection,
                    error,
                }));
                None
            }
        }
    }

    fn save_endpoint(&self, server_url: &str, base_url: &str) {
        if let Some(cache) = self.cache.as_ref()
            && let Some(server) = core::message_cache::server_key(server_url)
        {
            cache.save_endpoint(&server, base_url, self.host.unix_ms());
        }
    }

    pub(crate) fn fail(&self, server_url: &str, error: CoreError) -> CoreError {
        if error.is_unreachable() {
            let expected_user_id = lock(&self.auth).expected_user.clone();
            self.post(Msg::Saved(SavedMsg::Unreachable {
                server_url: server_url.to_owned(),
                expected_user_id,
            }));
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
        let result = self
            .sessions
            .connect_knowing(
                resolved.endpoint.clone(),
                bearer.clone(),
                expected_user_id,
                info,
            )
            .await;
        self.check_generation(generation)?;
        let server = match result {
            Ok(server) => server,
            Err(error) => {
                let error = CoreError::from(error);
                if error.requires_sign_in() && resolved.mode != CoreMode::LocalSingleUser {
                    self.sign_in_required(resolved, Some(error.clone()));
                    return Err(error);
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
        self.post(Msg::Connected {
            link: Link {
                endpoint: resolved.endpoint.clone(),
                bearer,
            },
            server: connected.clone(),
            sign_in: Some(self.sign_in_context(resolved)),
        });
        Ok(connected)
    }

    async fn connect(
        self: &Arc<Self>,
        server_url: &str,
        expected_user_id: Option<String>,
    ) -> Result<ConnectionPhase, CoreError> {
        let generation = self.advance_generation(self.direct_auth()?);
        lock(&self.auth).expected_user.clone_from(&expected_user_id);
        self.post(Msg::Disconnected {
            phase: ConnectionPhase::Discovering {
                server_url: server_url.to_owned(),
            },
        });
        self.post(Msg::Saved(SavedMsg::Connecting {
            server_url: server_url.to_owned(),
            expected_user_id: expected_user_id.clone(),
        }));
        self.sessions.disconnect();
        if self.demo.is_some() {
            return self.connect_demo(generation).await;
        }
        let recent = lock(&self.auth).recent_manifest.take();
        let saved_base_url = self.saved_endpoint(server_url);
        let resolved = match connection::resolve(
            &self.transport,
            server_url,
            self.config.url_policy,
            recent,
            self.host.clock.as_ref(),
        )
        .await
        {
            Ok(resolved) => resolved,
            Err(error) => {
                self.check_generation(generation)?;
                return Err(self.fail(server_url, error));
            }
        };
        let admin_view = !lock(&self.auth).admin_view_off;
        let resolved = Resolved {
            endpoint: resolved.endpoint.with_admin_view(admin_view),
            ..resolved
        };
        self.check_generation(generation)?;
        if saved_base_url.as_deref() != Some(resolved.endpoint.base_url()) {
            self.save_endpoint(server_url, resolved.endpoint.base_url());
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
            Ok(Some(credential)) => self
                .establish(generation, resolved, Some(credential.token), Some(user_id))
                .await
                .map(|server| ConnectionPhase::Connected { server }),
            Ok(None) => Ok(self.sign_in_required(resolved, None)),
            Err(error) => Ok(self.sign_in_required(resolved, Some(error.into()))),
        }
    }

    async fn connect_oidc(
        self: &Arc<Self>,
        generation: u64,
        resolved: &Resolved,
        expected_user_id: Option<String>,
    ) -> Result<ConnectionPhase, CoreError> {
        let server = OidcServer::new(resolved.endpoint.base_url()).map_err(CoreError::from)?;
        let stored = self.oidc()?.has_stored_grant(&server).await;
        self.check_generation(generation)?;
        match stored {
            Ok(true) => {}
            Ok(false) => return Ok(self.sign_in_required(resolved, None)),
            Err(error) => return Ok(self.sign_in_required(resolved, Some(error.into()))),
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
            Err(error) if error.is_network_failure() => {
                Err(self.fail(resolved.endpoint.base_url(), error.into()))
            }
            Err(error) => Ok(self.sign_in_required(resolved, Some(error.into()))),
        }
    }

    async fn connect_demo(&self, generation: u64) -> Result<ConnectionPhase, CoreError> {
        let endpoint = core::demo::demo_endpoint().map_err(CoreError::from)?;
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

    fn schedule_renewal(
        self: &Arc<Self>,
        generation: u64,
        resolved: &Resolved,
        server: &OidcServer,
        session: &oidc::OidcSession,
    ) {
        if let Some(delay) = session.renewal_delay_ms(self.host.unix_ms()) {
            self.schedule_renewal_after(generation, resolved, server, delay);
        }
    }

    fn schedule_renewal_after(
        self: &Arc<Self>,
        generation: u64,
        resolved: &Resolved,
        server: &OidcServer,
        delay_ms: u64,
    ) {
        let inner = Arc::clone(self);
        let resolved = resolved.clone();
        let server = server.clone();
        let timer = self.host.after(delay_ms, move || {
            let host = inner.host.clone();
            host.spawn(async move { inner.renew(generation, resolved, server).await });
        });
        self.install_renewal(generation, timer);
    }

    pub(crate) fn install_renewal(&self, generation: u64, timer: AbortHandle) {
        let mut auth = lock(&self.auth);
        if auth.generation == generation {
            if let Some(previous) = auth.renewal.replace(timer) {
                previous.abort();
            }
        } else {
            timer.abort();
        }
    }

    async fn renew(self: Arc<Self>, generation: u64, resolved: Resolved, server: OidcServer) {
        if self.check_generation(generation).is_err() {
            return;
        }
        let Ok(oidc) = self.oidc() else {
            return;
        };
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
                    core::auth::errors::AuthFailure::Expired
                        | core::auth::errors::AuthFailure::EndedByServer
                        | core::auth::errors::AuthFailure::SignInRequired
                );
                if dead {
                    self.post(Msg::Disconnected {
                        phase: ConnectionPhase::Disconnected,
                    });
                    self.sessions.disconnect();
                    self.sign_in_required(&resolved, Some(error.into()));
                } else {
                    self.post(Msg::Emit(CoreEvent::Error {
                        scope: ErrorScope::Connection,
                        error: error.into(),
                    }));
                    self.schedule_renewal_after(generation, &resolved, &server, RENEWAL_RETRY_MS);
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
                self.post(Msg::BearerRotated {
                    bearer,
                    expires_at_ms,
                });
                true
            }
            Err(SessionError::NotConnected) => {
                let user = lock(&self.auth).connected_user.clone();
                self.post(Msg::Disconnected {
                    phase: ConnectionPhase::Connecting {
                        base_url: resolved.endpoint.base_url().to_owned(),
                    },
                });
                match self
                    .establish(generation, resolved, Some(bearer), user)
                    .await
                {
                    Ok(_) => true,
                    Err(error) => {
                        self.post(Msg::Emit(CoreEvent::Error {
                            scope: ErrorScope::Connection,
                            error,
                        }));
                        false
                    }
                }
            }
            Err(error) => {
                self.post(Msg::Emit(CoreEvent::Error {
                    scope: ErrorScope::Connection,
                    error: error.into(),
                }));
                false
            }
        }
    }

    async fn poll_ticket(
        &self,
        resolved: &Resolved,
        login: &BrowserLogin,
        now: u64,
    ) -> Result<PollStatus, HostedAuthError> {
        let request = ticket::poll_request(&resolved.endpoint, login, now)?;
        let response = self
            .transport
            .send(request)
            .await
            .map_err(HostedAuthError::Transport)?;
        ticket::poll_status_from_response(login, &response)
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
            let status = self.poll_ticket(&resolved, &login, now).await;
            if !self.ticket_is_current(generation, ticket_id) {
                return;
            }
            match status {
                Ok(PollStatus::Pending) => {}
                Ok(PollStatus::Complete(credential)) => {
                    if let Err(error) = self.save_credential(&resolved, &credential).await {
                        self.post(Msg::Emit(CoreEvent::Error {
                            scope: ErrorScope::Connection,
                            error,
                        }));
                    }
                    let user = Some(credential.user_id.clone());
                    if let Err(error) = self
                        .establish(generation, &resolved, Some(credential.token), user)
                        .await
                    {
                        self.post(Msg::Emit(CoreEvent::Error {
                            scope: ErrorScope::Connection,
                            error,
                        }));
                    }
                    return;
                }
                Err(error) if ticket::should_keep_polling(&error) => {
                    self.post(Msg::Emit(CoreEvent::Error {
                        scope: ErrorScope::Connection,
                        error: error.into(),
                    }));
                }
                Err(error) => {
                    self.sign_in_required(&resolved, Some(error.into()));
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
            .attachment_draft(session_id)
            .map_err(CoreError::from)?
            .items()
            .iter()
            .map(core::attachments::DraftItem::id)
            .find(|id| id.get() == item_id)
            .ok_or_else(|| {
                CoreError::from(SessionError::Draft(
                    core::attachments::DraftError::UnknownItem,
                ))
            })
    }

    fn begin_paired_generation(&self, account_id: &str) -> Result<u64, CoreError> {
        let mut auth = lock(&self.auth);
        if matches!(self.transport, CoreTransport::Demo(_))
            || auth
                .paired_account
                .as_deref()
                .map_or(auth.generation != 0, |account| account != account_id)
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
        self.post(Msg::Disconnected {
            phase: ConnectionPhase::Connecting {
                base_url: server.base_url.clone(),
            },
        });
        let result = self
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
        let confirmed = result.map_err(|error| {
            let error = CoreError::from(error);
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
        self.post(Msg::Connected {
            link: Link {
                endpoint,
                bearer: None,
            },
            server: connected.clone(),
            sign_in: None,
        });
        drop(auth);
        Ok(connected)
    }
}

#[uniffi::export]
impl ClientCore {
    /// A core for real servers, over the host's transports.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Entropy`] when seeding reconnect jitter fails.
    #[uniffi::constructor]
    #[allow(
        clippy::too_many_arguments,
        reason = "one argument per host trait keeps the Swift initializer explicit"
    )]
    pub fn new(
        http: Arc<dyn HttpTransport>,
        streams: Arc<dyn EventStreamTransport>,
        sockets: Arc<dyn WebSocketTransport>,
        clock: Arc<dyn Clock>,
        scheduler: Arc<dyn Scheduler>,
        secure_store: Arc<dyn SecureStore>,
        entropy: Arc<dyn EntropySource>,
        config: HostConfig,
    ) -> Result<Arc<Self>, CoreError> {
        let entropy = ForeignEntropy(entropy);
        let seed = entropy.seed()?;
        let transport = CoreTransport::Foreign(ForeignHttp(http));
        let store = ForeignStore(secure_store);
        let oidc = OidcCredentials::new(transport.clone(), store.clone());
        let databricks = config
            .databricks
            .as_ref()
            .map(|settings| Arc::new(DatabricksAuth::new(settings)));
        Ok(Self::build(
            Host { clock, scheduler },
            config,
            transport,
            Transports {
                streams: Some(streams),
                sockets: Some(sockets),
                demo: None,
            },
            Some(store),
            Some(entropy),
            Some(oidc),
            databricks,
            seed,
        ))
    }

    /// A core over the offline sample server.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Decode`] when the bundled sample fails to load.
    #[uniffi::constructor]
    pub fn new_demo(
        clock: Arc<dyn Clock>,
        scheduler: Arc<dyn Scheduler>,
    ) -> Result<Arc<Self>, CoreError> {
        let demo = Arc::new(DemoTransport::sample().map_err(sample_failed)?);
        demo.set_now(i64::try_from(clock.unix_time_ms() / 1_000).unwrap_or(i64::MAX));
        Ok(Self::build(
            Host { clock, scheduler },
            HostConfig {
                url_policy: connection::UrlPolicy::Development,
                oidc_redirect: connection::OidcRedirect::None,
                databricks: None,
                cache_directory: None,
                timezone: None,
            },
            CoreTransport::Demo(Arc::clone(&demo)),
            Transports {
                streams: None,
                sockets: None,
                demo: Some(demo),
            },
            None,
            None,
            None,
            None,
            0x5eed,
        ))
    }

    /// Registers `listener` for every later event; returns its id.
    pub fn subscribe(&self, listener: Arc<dyn CoreListener>) -> u64 {
        self.inner.listeners.add(listener)
    }

    /// Removes a listener. Returns whether it was registered.
    pub fn unsubscribe(&self, id: u64) -> bool {
        self.inner.listeners.remove(id)
    }

    /// Whether the server uses accounts mode and needs its first administrator.
    pub fn needs_account_setup(&self) -> bool {
        lock(&self.inner.auth)
            .resolved
            .as_ref()
            .is_some_and(|resolved| resolved.mode == CoreMode::Accounts && resolved.needs_setup)
    }

    /// Starts a native OIDC sign-in redirecting to `redirect_uri`.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Oidc`] for an unaccepted redirect or failed RNG.
    pub fn begin_oidc_sign_in(&self, redirect_uri: String) -> Result<OidcChallenge, CoreError> {
        let inner = &self.inner;
        let resolved = inner.resolved()?;
        let accepted = resolved
            .manifest_auth
            .as_ref()
            .is_some_and(|auth| auth.accepts_native_redirect(&redirect_uri));
        let server = OidcServer::new(resolved.endpoint.base_url()).map_err(CoreError::from)?;
        if !accepted {
            return Err(core::auth::errors::OidcError::RedirectNotAccepted {
                host: server.host().to_owned(),
            }
            .into());
        }
        let attempt = oidc::begin_sign_in(&server, &redirect_uri, inner.entropy()?)
            .map_err(CoreError::from)?;
        let challenge = OidcChallenge {
            attempt_id: 0,
            authorize_url: attempt.authorize_url().to_owned(),
            callback_scheme: attempt.redirect().scheme().to_owned(),
            redirect_uri: attempt.redirect().as_str().to_owned(),
        };
        let mut auth = lock(&inner.auth);
        auth.next_attempt = auth.next_attempt.wrapping_add(1);
        let attempt_id = auth.next_attempt;
        auth.attempts.insert(attempt_id, attempt);
        drop(auth);
        inner.post(Msg::Phase(ConnectionPhase::SigningIn {
            base_url: resolved.endpoint.base_url().to_owned(),
        }));
        Ok(OidcChallenge {
            attempt_id,
            ..challenge
        })
    }

    /// Finishes a native OIDC sign-in with the callback URL, saves the grant and connects.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError`] for an unknown attempt, invalid callback, or exchange failure.
    pub async fn complete_oidc_sign_in(
        &self,
        attempt_id: u64,
        callback_url: String,
    ) -> Result<ConnectedServer, CoreError> {
        let inner = &self.inner;
        let (generation, attempt) = {
            let mut auth = lock(&inner.auth);
            let attempt = auth.attempts.remove(&attempt_id).ok_or_else(|| {
                CoreError::invalid_state("This sign-in is no longer in progress.")
            })?;
            (auth.generation, attempt)
        };
        let resolved = inner.resolved()?;
        let signed_in = inner
            .oidc()?
            .complete_sign_in(&attempt, &callback_url, inner.host.unix_ms())
            .await;
        inner.check_generation(generation)?;
        let signed_in = match signed_in {
            Ok(signed_in) => signed_in,
            Err(error) => {
                let error = CoreError::from(error);
                inner.sign_in_required(&resolved, Some(error.clone()));
                return Err(error);
            }
        };
        if let Some(error) = signed_in.stale_grant_error {
            inner.post(Msg::Emit(CoreEvent::Error {
                scope: ErrorScope::Connection,
                error: error.into(),
            }));
        }
        let connected = inner
            .establish(
                generation,
                &resolved,
                Some(signed_in.session.token.clone()),
                signed_in.user_id,
            )
            .await?;
        inner.schedule_renewal(generation, &resolved, attempt.server(), &signed_in.session);
        Ok(connected)
    }

    /// Abandons a native OIDC sign-in.
    pub fn cancel_oidc_sign_in(&self, attempt_id: u64) {
        let inner = &self.inner;
        let removed = lock(&inner.auth).attempts.remove(&attempt_id).is_some();
        if let (true, Ok(resolved)) = (removed, inner.resolved()) {
            inner.sign_in_required(&resolved, None);
        }
    }

    /// Starts the OIDC browser-ticket sign-in and polls in the background.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Auth`] when the server refuses to issue a ticket.
    pub async fn begin_browser_login(&self) -> Result<BrowserLoginInfo, CoreError> {
        let inner = &self.inner;
        let generation = lock(&inner.auth).generation;
        let resolved = inner.resolved()?;
        let pkce = PkcePair::generate(inner.entropy()?).map_err(CoreError::from)?;
        let request =
            ticket::ticket_request(&resolved.endpoint, &pkce.challenge).map_err(CoreError::from)?;
        let response = inner
            .transport
            .send(request)
            .await
            .map_err(CoreError::from)?;
        inner.check_generation(generation)?;
        let login = ticket::browser_login_from_response(
            &resolved.endpoint,
            &response,
            pkce.verifier,
            inner.host.unix_ms(),
        )
        .map_err(CoreError::from)?;
        let info = BrowserLoginInfo {
            login_url: login.login_url.clone(),
            user_code: login.user_code.clone(),
            expires_at_ms: login.expires_at_ms,
        };
        inner.post(Msg::Phase(ConnectionPhase::AwaitingBrowserLogin {
            base_url: resolved.endpoint.base_url().to_owned(),
            login: info.clone(),
        }));
        let ticket_id = {
            let mut auth = lock(&inner.auth);
            auth.browser_ticket = auth.browser_ticket.wrapping_add(1);
            auth.browser_ticket
        };
        inner
            .host
            .spawn(Arc::clone(inner).poll_browser_login(generation, ticket_id, resolved, login));
        Ok(info)
    }

    /// Signs out: forgets and revokes the saved grant, then disconnects.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError`] when the saved credential could not be deleted.
    pub async fn sign_out(&self) -> Result<(), CoreError> {
        let inner = &self.inner;
        if lock(&inner.auth).paired_account.is_some() {
            self.disconnect();
            return Ok(());
        }
        inner.post(Msg::Saved(SavedMsg::ForgetAccount));
        let resolved = inner.resolved()?;
        let user = lock(&inner.auth).connected_user.clone();
        let generation = inner.begin_generation();
        inner.post(Msg::Disconnected {
            phase: ConnectionPhase::Disconnected,
        });
        inner.sessions.disconnect();
        let result = match &resolved.mode {
            CoreMode::Oidc => {
                let server =
                    OidcServer::new(resolved.endpoint.base_url()).map_err(CoreError::from)?;
                let report = inner.oidc()?.sign_out(&server).await;
                if let Some(core::auth::errors::RevokeOutcome::Failed(cause)) = &report.revocation {
                    inner.post(Msg::Emit(CoreEvent::Error {
                        scope: ErrorScope::Connection,
                        error: CoreError::Oidc {
                            kind: crate::errors::OidcErrorKind::Network,
                            failure: crate::errors::AuthFailure::Transport,
                            message: format!("The server could not revoke the sign-in: {cause:?}"),
                        },
                    }));
                }
                if let Some(error) = report.load_error {
                    inner.post(Msg::Emit(CoreEvent::Error {
                        scope: ErrorScope::Connection,
                        error: error.into(),
                    }));
                }
                report
                    .delete_error
                    .map_or(Ok(()), |error| Err(error.into()))
            }
            CoreMode::Accounts => match user {
                Some(user) => accounts::remove_credential(
                    inner.store()?,
                    &resolved.endpoint.identity_scope(&user),
                )
                .await
                .map_err(CoreError::from),
                None => Ok(()),
            },
            CoreMode::Proxy if resolved.databricks_workspace.is_some() => {
                inner.forget_databricks_grant(&resolved).await
            }
            CoreMode::LocalSingleUser | CoreMode::Proxy | CoreMode::Unsupported { .. } => Ok(()),
        };
        if inner.check_generation(generation).is_ok() {
            inner.sign_in_required(&resolved, None);
        }
        result
    }

    /// Ends the connection and every stream while keeping open session state.
    pub fn disconnect(&self) {
        self.inner.begin_generation();
        self.inner.post(Msg::Disconnected {
            phase: ConnectionPhase::Disconnected,
        });
        self.inner.sessions.disconnect();
    }

    /// Stages a file in `session_id`'s draft; returns its id.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError`] when the file violates attachment or draft policy.
    pub fn add_attachment(
        &self,
        session_id: String,
        filename: String,
        media_type: Option<String>,
        data: Vec<u8>,
    ) -> Result<u64, CoreError> {
        let policy = self.inner.sessions.attachment_policy();
        let file = UploadFile::under(&filename, media_type.as_deref(), data, &policy)
            .map_err(CoreError::from)?;
        self.inner
            .sessions
            .add_attachment(&session_id, file)
            .map(core::attachments::DraftItemId::get)
            .map_err(CoreError::from)
    }

    /// Removes a staged file.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`] when the item is unknown.
    pub fn remove_attachment(&self, session_id: String, item_id: u64) -> Result<(), CoreError> {
        let item = self.inner.draft_item(&session_id, item_id)?;
        self.inner
            .sessions
            .remove_attachment(&session_id, item)
            .map_err(CoreError::from)
    }

    /// Pin Mac sharing to the current direct account and connection.
    ///
    /// # Errors
    ///
    /// Returns a connection error when the account is unavailable.
    pub fn paired_workspace_generation(&self, account_id: String) -> Result<u64, CoreError> {
        self.require_non_demo()?;
        Ok(self
            .inner
            .sessions
            .paired_workspace_generation(&account_id)?)
    }

    /// Build an authorized upstream HTTP, event stream, or socket request for the Mac transport.
    ///
    /// # Errors
    ///
    /// Returns a connection or permission error for a stale link or a disallowed request.
    pub fn prepare_paired_workspace_request(
        &self,
        account_id: String,
        generation: u64,
        kind: PairedRequestKind,
        request: HttpRequest,
    ) -> Result<HttpRequest, CoreError> {
        self.require_non_demo()?;
        Ok(self.inner.sessions.prepare_paired_workspace_request(
            &account_id,
            generation,
            kind,
            request,
        )?)
    }

    /// Stops every connection, sign-in, renewal, and the engine.
    pub fn shutdown(&self) {
        self.inner.begin_generation();
        self.inner.post(Msg::Shutdown);
    }
}

session_methods! {
    /// Normalizes `server_url` and reads its `/.well-known/omnigent.json`.
    async fn discover_server(server_url: String) -> ServerDiscovery => raw |this| {
        drop(this.inner.direct_auth()?);
        let (url, discovery) = connection::discover(&this.inner.transport, &server_url, this.inner.config.url_policy).await?;
        lock(&this.inner.auth).recent_manifest = Some(RecentManifest { url, discovery: discovery.clone(), read_at_ms: this.inner.host.now_ms() });
        Ok(discovery)
    };
    /// Connects to `server_url` and confirms identity or requests sign-in.
    async fn connect(server_url: String, expected_user_id: Option<String>) -> ConnectionPhase => raw |this| {
        let answer = this.inner.connect(&server_url, expected_user_id).await;
        this.events_published().await;
        answer
    };
    /// Signs in with a username and password (accounts mode), saves the credential and connects.
    async fn sign_in_with_password(username: String, password: String) -> ConnectedServer => raw |this|
        this.password_flow(PasswordFlow::SignIn, username, password).await;
    /// Creates the server's first administrator (`POST /auth/setup`), saves the credential and connects.
    async fn create_first_admin(username: String, password: String) -> ConnectedServer => raw |this|
        this.password_flow(PasswordFlow::Create(AccountCreation::FirstAdmin), username, password).await;
    /// Creates an invited account (`POST /auth/register`), saves the credential and connects.
    async fn register_account(invite: String, username: String, password: String) -> ConnectedServer => raw |this|
        this.password_flow(PasswordFlow::Create(AccountCreation::Invited { invite }), username, password).await;
    /// Sends the composer text and uploaded attachments of `session_id`.
    async fn send_message(session_id: String, text: String) -> MessageSent => raw |this| {
        let sent = this.inner.sessions.send_message(&session_id, &text).await;
        this.finish_send(sent).await
    };
    /// Sends a message with `@`-tagged workspace `paths` prepended for `harness`.
    async fn send_message_mentioning(session_id: String, text: String, harness: Option<String>, paths: Vec<String>) -> MessageSent => raw |this| {
        let sent = this.inner.sessions.send_message_mentioning(&session_id, &text, harness.as_deref(), &paths).await;
        this.finish_send(sent).await
    };
    /// The decisions `session_id` is currently waiting on, read fresh from the server.
    async fn pending_decisions(session_id: String) -> Vec<DecisionCard> => raw |this| {
        let decisions = this.inner.sessions.pending_decisions(&session_id).await.map_err(CoreError::from)?;
        Ok(decisions.into_iter().map(|d| DecisionCard::from_core(d, false)).collect())
    };
    /// Reads a projected message-image reference or session file on this server.
    async fn attachment_preview(session_id: String, reference: String) -> AttachmentPreview => raw |this|
        this.inner.sessions.attachment_preview(&session_id, &reference).await
            .map(|p| AttachmentPreview { data: p.data, file_extension: p.file_extension.to_owned() })
            .map_err(CoreError::from);
    /// Uploads one staged file. Never uploads a file twice.
    async fn upload_attachment(session_id: String, item_id: u64) -> () => raw |this|
        this.upload_staged(&session_id, item_id, false).await;
    /// Uploads one staged file to a newly created session before its live stream opens.
    async fn upload_first_attachment(session_id: String, item_id: u64) -> () => raw |this|
        this.upload_staged(&session_id, item_id, true).await;
    /// Uploads a staged file through a platform-owned transfer with progress callbacks.
    async fn transfer_attachment(session_id: String, item_id: u64, first_message: bool, transport: Arc<dyn AttachmentTransport>) -> () => raw |this| {
        let (item, boundary) = this.prepare_upload(&session_id, item_id)?;
        let sessions = &this.inner.sessions;
        sessions.upload_attachment_using(&session_id, item, &boundary, !first_message, |request, attempt| {
            let progress = Arc::new(AttachmentProgress { sessions: Arc::clone(sessions), attempt });
            async move { transport.send_upload(request, progress).await }
        }).await.map(|_| ()).map_err(CoreError::from)
    };
    /// Connect a dedicated phone core through its pinned Mac transports.
    async fn connect_paired_workspace(server: ConnectedServer) -> ConnectedServer => raw |this| {
        let result = this.inner.attach_paired(server).await;
        this.events_published().await;
        result
    };
}

session_methods! {
    /// Deletes this device's saved copy of `server_url`'s sessions for every account.
    post forget_saved_server(server_url: String) => Msg::Saved(SavedMsg::ForgetServer(server_url));
    /// Reloads the session list, keeping every page already loaded.
    post refresh_sessions() => Msg::List(ListMsg::Refresh);
    /// Loads the next page of sessions after the list's rows.
    post load_more_sessions() => Msg::List(ListMsg::LoadMore);
    /// Sets whether the sidebar shows archived sessions.
    post set_sidebar_shows_archived(shown: bool) => Msg::List(ListMsg::ShowArchived(shown));
    /// Sets the project folders the sidebar shows open.
    post set_open_project_folders(folder_ids: Vec<String>)
        => Msg::List(ListMsg::OpenFolders(folder_ids.into_iter().collect()));
    /// Reads `project`'s folder's first page, or with `next` the page after its loaded ones.
    post load_project_folder(project: ProjectSummary, next: bool)
        => Msg::List(ListMsg::LoadFolder(project, next));
    /// Starts watching `session_id`.
    post open_session(session_id: String) => Msg::Open(session_id);
    /// Loads the page of history above an open session's rows.
    post load_older_history(session_id: String) => Msg::History(HistoryMsg::Load(session_id));
    /// Stops watching `session_id`.
    post close_session(session_id: String) => Msg::Close(session_id);
    /// Reopens streams and reconciles after returning to the foreground.
    post foreground() => Msg::Foreground;
    /// Sets the active session and window focus for read state and notifications.
    post set_view(active_session_id: Option<String>, window_focused: bool)
        => Msg::View(View { active_session_id, focused: window_focused });
    /// Sets whether the app may show notifications.
    post set_notifications_allowed(allowed: bool) => Msg::NotificationsAllowed(allowed);
    /// Cancels the session's active turn.
    fwd interrupt(session_id: String = r) -> ();
    /// Answers a decision card on the dedicated resolve route.
    async fn resolve_decision(
        session_id: String,
        decision_id: String,
        response: DecisionResponse,
    ) -> ()
        => |s| async move {
            let response = response.into();
            s.resolve_decision(&session_id, &decision_id, &response).await
        };
    /// The composer text the core tracks for `session_id`.
    fn composer_text(session_id: String) -> Result<String> => |s| s.composer_text(&session_id);
    /// Records the composer text, so a send that completes later keeps newer text.
    fn update_composer(session_id: String, text: String) -> Result<()>
        => |s| s.update_composer(&session_id, &text);
    /// `session_id`'s staged files.
    fn attachment_draft(session_id: String) -> Result<AttachmentDraft>
        => |s| s.attachment_draft(&session_id).map(Into::into);
    /// Marks an uncertain send reviewed so sending is allowed again.
    fn acknowledge_uncertain_send(session_id: String) -> Result<bool>
        => |s| s.acknowledge_uncertain_send(&session_id);
    /// Whether a send to `session_id` is in flight or awaiting review.
    fn is_send_blocked(session_id: String) -> Result<bool>
        => |s| s.is_send_blocked(&session_id);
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
        let request = match &flow {
            PasswordFlow::SignIn => accounts::login_request(
                &resolved.endpoint,
                &username,
                &password,
                AccountLoginOptions {
                    issue_refresh: false,
                },
            ),
            PasswordFlow::Create(creation) => account_creation::creation_request(
                &resolved.endpoint,
                creation,
                &username,
                &password,
            ),
        }
        .map_err(CoreError::from)?;
        let response = inner.transport.send(request).await;
        inner.check_generation(generation)?;
        let credential = response
            .map_err(HostedAuthError::from)
            .and_then(|response| {
                match flow {
                    PasswordFlow::SignIn => {
                        omnigent_core::auth::mode::check_json_response(&response, false)?;
                    }
                    PasswordFlow::Create(_) => {
                        account_creation::check_creation_response(&response)?;
                    }
                }
                accounts::credential_from_login(&response.body, inner.host.unix_ms())
            });
        let credential = match credential {
            Ok(credential) => credential,
            Err(error) => {
                let error = CoreError::from(error);
                inner.sign_in_required(&resolved, Some(error.clone()));
                return Err(error);
            }
        };
        if let Err(error) = inner.save_credential(&resolved, &credential).await {
            if inner.check_generation(generation).is_ok() {
                inner.sign_in_required(&resolved, Some(error.clone()));
            }
            return Err(error);
        }
        inner.check_generation(generation)?;
        let user = Some(credential.user_id.clone());
        inner
            .establish(generation, &resolved, Some(credential.token), user)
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
            self.inner
                .sessions
                .upload_first_attachment(session_id, item, &boundary)
                .await
        } else {
            self.inner
                .sessions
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
        let sent = result.map_err(CoreError::from)?;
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
        let demo = transports.demo.clone();
        let sockets = transports.sockets.clone();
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
            .map(|directory| Arc::new(MessageCache::new(directory, tx.clone())));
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
    pub(crate) fn flush_message_cache(&self) {
        if let Some(cache) = &self.inner.cache {
            cache.flush();
        }
    }
}

export_fns! {
    /// Secure-store namespaces the core uses for Keychain inspection or migration.
    fn secure_store_namespaces() -> Vec<String> => vec![
        SecureStoreKey::OIDC_NAMESPACE.to_owned(),
        SecureStoreKey::ACCOUNTS_NAMESPACE.to_owned(),
        SecureStoreKey::DATABRICKS_NAMESPACE.to_owned(),
    ];
}

#[cfg(test)]
#[path = "client_tests.rs"]
mod tests;
