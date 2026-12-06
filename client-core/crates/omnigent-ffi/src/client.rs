//! [`ClientCore`]: the object Swift holds per server window.
//!
//! Calls that answer one question (`discover_server`, `send_message`, ...) are async methods
//! that throw [`CoreError`]. Everything that changes over time (the connection phase, the
//! session list, transcripts, decisions, notifications, background failures) arrives through
//! [`CoreListener`] as [`CoreEvent`]s, in order.

use std::collections::HashMap;
use std::fmt;
use std::sync::{Arc, Mutex, MutexGuard};

use futures::channel::mpsc::UnboundedSender;
use futures::future::AbortHandle;
use omnigent_core as core;
use omnigent_core::SessionError;
use omnigent_core::attachments::{UploadFile, UploadState};
use omnigent_core::auth::account_creation::{self, AccountCreation};
use omnigent_core::auth::accounts::{self, AccountLoginOptions};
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
    HttpTransport, Scheduler, SecureStore, WebSocketTransport,
};
use crate::message_cache::MessageCache;
use crate::runtime::{CoreTransport, Host, Sessions, post};

/// How the server signs users in (`auth.mode` in the manifest).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum AuthMode {
    /// OIDC, including the native loopback sign-in.
    Oidc,
    /// Built-in username/password accounts.
    Accounts,
    /// Identity from a trusted reverse-proxy header.
    Header,
    /// An embedding app's own provider.
    Custom,
    /// No sign-in (`none`).
    Unauthenticated,
    /// A mode newer than this client; never treated as a known one.
    Unknown {
        /// The mode string as sent.
        value: String,
    },
}

/// What the client learned about a server before signing in.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ServerDiscovery {
    /// The normalized server URL, mount path included.
    pub base_url: String,
    /// Operator display name; display only, never for trust decisions.
    pub server_name: Option<String>,
    /// Server package version; informational.
    pub server_version: Option<String>,
    /// Oldest client build the server supports; none means no floor.
    pub min_client_version: Option<String>,
    /// Absent when the server predates the manifest or its `auth` block.
    pub auth_mode: Option<AuthMode>,
    /// Private-use-scheme redirects the server accepts for native sign-in.
    pub native_redirect_uris: Vec<String>,
}

impl From<core::AuthMode> for AuthMode {
    fn from(mode: core::AuthMode) -> Self {
        match mode {
            core::AuthMode::Oidc => Self::Oidc,
            core::AuthMode::Accounts => Self::Accounts,
            core::AuthMode::Header => Self::Header,
            core::AuthMode::Custom => Self::Custom,
            core::AuthMode::None => Self::Unauthenticated,
            core::AuthMode::Unknown { value } => Self::Unknown { value },
        }
    }
}

impl From<core::ServerDiscovery> for ServerDiscovery {
    fn from(discovery: core::ServerDiscovery) -> Self {
        Self {
            base_url: discovery.base_url,
            server_name: discovery.server_name,
            server_version: discovery.server_version,
            min_client_version: discovery.min_client_version,
            auth_mode: discovery.auth_mode.map(Into::into),
            native_redirect_uris: discovery.native_redirect_uris,
        }
    }
}

/// A sent message and the composer text to show after it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MessageSent {
    /// The message was persisted or queued.
    pub queued: bool,
    /// The persisted item id; it arrives again in `session.input.consumed`.
    pub item_id: Option<String>,
    /// A native-terminal pending input id.
    pub pending_id: Option<String>,
    /// The composer text now: cleared unless the user kept typing meanwhile.
    pub draft: String,
}

/// Where one staged file's upload stands.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum UploadStatus {
    /// Staged, not uploaded.
    Staged,
    /// Uploading.
    Uploading {
        /// 0 to 1.
        progress: f64,
    },
    /// Uploaded.
    Uploaded {
        /// The session file id.
        file_id: String,
    },
    /// Failed; it may be retried.
    Failed {
        /// Why, for display.
        message: String,
    },
    /// The file may already be stored; review before retrying.
    Uncertain {
        /// Why, for display.
        message: String,
    },
}

/// One staged file.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct DraftAttachment {
    /// Identifies it in this draft.
    pub id: u64,
    /// File name.
    pub filename: String,
    /// Resolved media type.
    pub media_type: String,
    /// Size in bytes.
    pub byte_count: u64,
    /// An image.
    pub is_image: bool,
    /// Upload state.
    pub status: UploadStatus,
}

/// A message attachment's bytes, for an inline preview.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AttachmentPreview {
    /// The exact bytes the server returned.
    pub data: Vec<u8>,
    /// The safe extension for its media type (`png`, `pdf`, ...).
    pub file_extension: String,
}

/// A session's composer attachments.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct AttachmentDraft {
    /// Staged files, in order.
    pub items: Vec<DraftAttachment>,
    /// Why the last selection was refused.
    pub selection_error: Option<String>,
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

/// How long a renewal that failed for a passing reason waits before the next attempt.
pub(crate) const RENEWAL_RETRY_MS: u64 = 60_000;

/// Sign-in work tied to the current connection; replaced by every connect.
#[derive(Default)]
pub(crate) struct AuthState {
    pub(crate) generation: u64,
    pub(crate) resolved: Option<Resolved>,
    pub(crate) connected_user: Option<String>,
    /// A core using the paired transport stays bound to this account for its lifetime.
    pub(crate) paired_account: Option<String>,
    /// The account the current connect asked for, whose saved copy shows if it fails offline.
    expected_user: Option<String>,
    attempts: HashMap<u64, OidcSignInAttempt>,
    next_attempt: u64,
    /// The browser ticket whose poller is current; a new ticket or a connection retires it.
    browser_ticket: u64,
    pub(crate) renewal: Option<AbortHandle>,
    /// The manifest the last discovery read, which the connect after it reuses once.
    recent_manifest: Option<RecentManifest>,
    /// The next connect turns the admin view off (see `ClientCore::set_admin_view`).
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
    /// The WebSocket transport, for terminal attaches; absent in the demo.
    pub(crate) sockets: Option<Arc<dyn WebSocketTransport>>,
    demo: Option<Arc<DemoTransport>>,
    pub(crate) auth: Mutex<AuthState>,
    /// This device's saved copy of sessions, which the engine reads and writes; a connect reads
    /// the server's saved API root from it, and tests flush it.
    cache: Option<Arc<MessageCache>>,
}

/// The client core for one server connection. Safe to share across threads.
#[derive(uniffi::Object)]
pub struct ClientCore {
    pub(crate) inner: Arc<Inner>,
}

impl fmt::Debug for ClientCore {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("ClientCore")
    }
}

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

    /// A multipart boundary for uploading `item_id`: random, or fixed in the offline demo,
    /// which has no entropy source and ignores upload bodies.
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

    /// Starts a new connection generation, cancelling sign-in work of the old one.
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
            mode: resolved.mode.clone().into(),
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

    /// The API root `server_url`'s manifest named on an earlier connect, as this device saved it.
    fn saved_endpoint(&self, server_url: &str) -> Option<String> {
        let cache = self.cache.as_ref()?;
        let server = core::message_cache::server_key(server_url)?;
        match cache.read_endpoint(&server) {
            Ok(base_url) => base_url,
            Err(error) => {
                self.post(Msg::Saved(SavedMsg::Failed {
                    failure: crate::message_cache::CacheFailureScope::Connection,
                    error,
                }));
                None
            }
        }
    }

    /// Saves the API root `server_url`'s manifest names, for the next connect.
    fn save_endpoint(&self, server_url: &str, base_url: &str) {
        let Some(cache) = self.cache.as_ref() else {
            return;
        };
        if let Some(server) = core::message_cache::server_key(server_url) {
            cache.save_endpoint(&server, base_url, self.host.unix_ms());
        }
    }

    pub(crate) fn fail(&self, server_url: &str, error: CoreError) -> CoreError {
        // Ahead of the phase, so the app shows the saved copy instead of the failure screen.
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

    /// Confirms identity with `bearer` and hands the connection to the engine.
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
        // The `/v1/info` the mode came from a moment ago also answers the identity check's.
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
            mode: resolved.mode.clone().into(),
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
        // The saved list shows while the connect runs, before its first read.
        self.post(Msg::Saved(SavedMsg::Connecting {
            server_url: server_url.to_owned(),
            expected_user_id: expected_user_id.clone(),
        }));
        // Until a new connection is up, nothing may still reach the server being left.
        self.sessions.disconnect();
        if self.demo.is_some() {
            return self.connect_demo(generation).await;
        }
        // The manifest the discovery before this connect read is not read again.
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
        // The server's auth mode decides, never the host: `resolve_mode` reports the local
        // runtime (`none` or `header` plus `single_user`) as `LocalSingleUser`, and an accounts or
        // OIDC server on 127.0.0.1 signs in like a hosted one.
        match &resolved.mode {
            CoreMode::LocalSingleUser => self
                .establish(generation, &resolved, None, None)
                .await
                .map(|server| ConnectionPhase::Connected { server }),
            CoreMode::Accounts => {
                let Some(user_id) = expected_user_id else {
                    return Ok(self.sign_in_required(&resolved, None));
                };
                let scope = resolved.endpoint.identity_scope(&user_id);
                let loaded =
                    accounts::load_credential(self.store()?, &scope, self.host.unix_ms()).await;
                self.check_generation(generation)?;
                match loaded {
                    Ok(Some(credential)) => self
                        .establish(generation, &resolved, Some(credential.token), Some(user_id))
                        .await
                        .map(|server| ConnectionPhase::Connected { server }),
                    Ok(None) => Ok(self.sign_in_required(&resolved, None)),
                    Err(error) => Ok(self.sign_in_required(&resolved, Some(error.into()))),
                }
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
            Err(error) => {
                return Ok(self.sign_in_required(resolved, Some(error.into())));
            }
        }
        let refreshed = self.oidc()?.refresh(&server, self.host.unix_ms()).await;
        self.check_generation(generation)?;
        match refreshed {
            Ok(session) => {
                let token = session.token.clone();
                let connected = self
                    .establish(generation, resolved, Some(token), expected_user_id)
                    .await?;
                self.schedule_renewal(generation, resolved, &server, &session);
                Ok(ConnectionPhase::Connected { server: connected })
            }
            // Not reaching the server says nothing about the grant: offer Retry, not sign-in.
            Err(error) if error.is_network_failure() => {
                Err(self.fail(resolved.endpoint.base_url(), error.into()))
            }
            Err(error) => Ok(self.sign_in_required(resolved, Some(error.into()))),
        }
    }

    async fn connect_demo(&self, generation: u64) -> Result<ConnectionPhase, CoreError> {
        let endpoint = core::demo::demo_endpoint().map_err(CoreError::from)?;
        let resolved = Resolved {
            discovery: core::ServerDiscovery {
                base_url: endpoint.base_url().to_owned(),
                server_name: Some("Offline demo".to_owned()),
                server_version: None,
                min_client_version: None,
                auth_mode: Some(core::AuthMode::None),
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

    /// Renews the OIDC session before it expires, then reconnects with the new token.
    fn schedule_renewal(
        self: &Arc<Self>,
        generation: u64,
        resolved: &Resolved,
        server: &OidcServer,
        session: &oidc::OidcSession,
    ) {
        let Some(delay) = session.renewal_delay_ms(self.host.unix_ms()) else {
            return;
        };
        self.schedule_renewal_after(generation, resolved, server, delay);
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

    /// Makes `timer` the one pending renewal of `generation`.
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
                // A dead grant needs the user; anything else (the network, a locked store) passes,
                // and the session in hand keeps working meanwhile.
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

    /// Puts a renewed bearer for the same identity in place without a reconnect: the REST
    /// client signs later requests with it, and the engine opens later stream and socket
    /// attempts with it (live ones keep running). When the connection already ended (a `401`
    /// raced the renewal), connects again with the new bearer instead. Returns whether the
    /// credential is in use.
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

    /// One poll of a browser login's ticket.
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

    /// Whether a browser ticket is still the one being waited for.
    fn ticket_is_current(&self, generation: u64, ticket_id: u64) -> bool {
        let auth = lock(&self.auth);
        auth.generation == generation && auth.browser_ticket == ticket_id
    }

    /// Saves an accounts-style credential.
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

    pub(crate) fn draft_item(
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
}

#[uniffi::export]
impl ClientCore {
    /// A core for real servers, over the host's transports.
    ///
    /// # Errors
    ///
    /// [`CoreError::Entropy`] when the host RNG fails while seeding reconnect jitter.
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

    /// A core over the offline sample server: no network, no sign-in. `connect` ignores its URL
    /// and opens the sample sessions; replies stream on the scheduler.
    ///
    /// # Errors
    ///
    /// [`CoreError::Decode`] when the bundled sample does not load.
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

    /// Normalizes `server_url` and reads its `/.well-known/omnigent.json`. A 404 is not an
    /// error: it yields a discovery with no auth mode.
    ///
    /// # Errors
    ///
    /// [`CoreError::InvalidUrl`], [`CoreError::Transport`], [`CoreError::HttpStatus`],
    /// [`CoreError::Decode`].
    pub async fn discover_server(&self, server_url: String) -> Result<ServerDiscovery, CoreError> {
        drop(self.inner.direct_auth()?);
        let (url, discovery) = connection::discover(
            &self.inner.transport,
            &server_url,
            self.inner.config.url_policy,
        )
        .await?;
        lock(&self.inner.auth).recent_manifest = Some(RecentManifest {
            url,
            discovery: discovery.clone(),
            read_at_ms: self.inner.host.now_ms(),
        });
        Ok(discovery.into())
    }

    /// Connects to `server_url`: discovery, then a saved credential if there is one (OIDC grant,
    /// or the accounts credential of `expected_user_id`), then identity confirmation. Returns
    /// `Connected`, or `SignInRequired` with the methods to offer. Progress is also reported
    /// as `ConnectionChanged` events, all published by the time this answers: a host that
    /// takes the answer is not then sent an earlier phase.
    ///
    /// # Errors
    ///
    /// Discovery and connect failures (the phase becomes `Failed`), and
    /// [`CoreError::InvalidState`] when a newer connect replaced this one.
    pub async fn connect(
        &self,
        server_url: String,
        expected_user_id: Option<String>,
    ) -> Result<ConnectionPhase, CoreError> {
        let answer = self.inner.connect(&server_url, expected_user_id).await;
        self.events_published().await;
        answer
    }

    /// Signs in with a username and password (accounts mode), saves the credential and
    /// connects.
    ///
    /// # Errors
    ///
    /// [`CoreError::Auth`] for a refused sign-in, then connect failures.
    pub async fn sign_in_with_password(
        &self,
        username: String,
        password: String,
    ) -> Result<ConnectedServer, CoreError> {
        self.password_flow(PasswordFlow::SignIn, username, password)
            .await
    }

    /// Starts a native OIDC sign-in redirecting to `redirect_uri` (the app's registered scheme,
    /// or the loopback URI of a listener the host just started). Present `authorize_url` and pass
    /// the callback to [`Self::complete_oidc_sign_in`].
    ///
    /// # Errors
    ///
    /// [`CoreError::Oidc`] for a redirect the server does not accept or a failed RNG.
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

    /// Finishes a native OIDC sign-in with the callback URL the sheet or listener received,
    /// saves the refresh grant and connects.
    ///
    /// # Errors
    ///
    /// [`CoreError::Oidc`] for an invalid callback, a refusal or a failed exchange;
    /// [`CoreError::InvalidState`] for an unknown attempt.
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

    /// Abandons a native OIDC sign-in (the user closed the sheet).
    pub fn cancel_oidc_sign_in(&self, attempt_id: u64) {
        let inner = &self.inner;
        let removed = lock(&inner.auth).attempts.remove(&attempt_id).is_some();
        if let (true, Ok(resolved)) = (removed, inner.resolved()) {
            inner.sign_in_required(&resolved, None);
        }
    }

    /// Starts the OIDC browser-ticket sign-in: open `login_url`; the core polls in the background
    /// and connects once it is approved (phase `AwaitingBrowserLogin`, then `Connected`).
    ///
    /// # Errors
    ///
    /// [`CoreError::Auth`] when the server refuses to issue a ticket.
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
        let poller = Arc::clone(inner);
        inner
            .host
            .spawn(poller.poll_browser_login(generation, ticket_id, resolved, login));
        Ok(info)
    }

    /// Signs out: forgets and revokes the OIDC grant or the accounts credential, then
    /// disconnects. Revocation failures are reported as events; the local sign-out still holds.
    ///
    /// # Errors
    ///
    /// [`CoreError::Oidc`] or [`CoreError::Auth`] when the saved credential could not be deleted.
    pub async fn sign_out(&self) -> Result<(), CoreError> {
        let inner = &self.inner;
        if lock(&inner.auth).paired_account.is_some() {
            self.disconnect();
            return Ok(());
        }
        // Whatever else fails, the account's saved copy of its sessions goes.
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
        // A connect that began during a slow revoke owns the phase now.
        if inner.check_generation(generation).is_ok() {
            inner.sign_in_required(&resolved, None);
        }
        result
    }

    /// Deletes this device's saved copy of `server_url`'s sessions, for every account, as
    /// removing the server from the app should. Saving for it stops if it is the server in use.
    /// A failure arrives as an `Error` event.
    pub fn forget_saved_server(&self, server_url: String) {
        self.inner
            .post(Msg::Saved(SavedMsg::ForgetServer(server_url)));
    }

    /// Ends the connection and every stream. Open sessions keep their state for the next
    /// connect.
    pub fn disconnect(&self) {
        self.inner.begin_generation();
        self.inner.post(Msg::Disconnected {
            phase: ConnectionPhase::Disconnected,
        });
        self.inner.sessions.disconnect();
    }

    /// Reloads the session list, keeping every page already loaded.
    pub fn refresh_sessions(&self) {
        self.inner
            .post(Msg::List(crate::list_driver::ListMsg::Refresh));
    }

    /// Loads the page of sessions after the list's rows. It arrives as a `SessionListChanged`
    /// upsert; `SessionListPagingChanged` reports progress and whether more remain.
    pub fn load_more_sessions(&self) {
        self.inner
            .post(Msg::List(crate::list_driver::ListMsg::LoadMore));
    }

    /// Whether the sidebar shows archived sessions. The list holds unarchived sessions only, as
    /// the web's sidebar reads them, until it does; a change reads its first page again.
    pub fn set_sidebar_shows_archived(&self, shown: bool) {
        self.inner
            .post(Msg::List(crate::list_driver::ListMsg::ShowArchived(shown)));
    }

    /// The project folders the sidebar shows open (`project_folder_id`s). The core reads each
    /// one's first page as soon as the projects are known, and again with each list reload; the
    /// sessions arrive as `SessionListChanged` upserts, the pages as `ProjectFoldersChanged`.
    pub fn set_open_project_folders(&self, folder_ids: Vec<String>) {
        self.inner
            .post(Msg::List(crate::list_driver::ListMsg::OpenFolders(
                folder_ids.into_iter().collect(),
            )));
    }

    /// Reads `project`'s folder's first page, or with `next` the page after its loaded ones (a
    /// folder's Show more). Nothing is read while a page loads, for a first page already loaded
    /// or read, or once every member is loaded.
    pub fn load_project_folder(&self, project: crate::sessions::ProjectSummary, next: bool) {
        self.inner
            .post(Msg::List(crate::list_driver::ListMsg::LoadFolder(
                project.into(),
                next,
            )));
    }

    /// Starts watching `session_id`: a `TranscriptReset`, then its stream and history.
    pub fn open_session(&self, session_id: String) {
        self.inner.post(Msg::Open(session_id));
    }

    /// Loads the page of history above an open session's rows. It arrives as a
    /// `TranscriptChanged` that inserts rows at the top; `HistoryPagingChanged` reports progress.
    pub fn load_older_history(&self, session_id: String) {
        self.inner
            .post(Msg::History(crate::history_driver::HistoryMsg::Load(
                session_id,
            )));
    }

    /// Stops watching `session_id`.
    pub fn close_session(&self, session_id: String) {
        self.inner.post(Msg::Close(session_id));
    }

    /// The app returned to the foreground: reopen streams and reconcile.
    pub fn foreground(&self) {
        self.inner.post(Msg::Foreground);
    }

    /// The session the user is looking at, and whether its window is focused.
    pub fn set_view(&self, active_session_id: Option<String>, window_focused: bool) {
        self.inner.post(Msg::View(View {
            active_session_id,
            focused: window_focused,
        }));
    }

    /// Whether the app may show notifications.
    pub fn set_notifications_allowed(&self, allowed: bool) {
        self.inner.post(Msg::NotificationsAllowed(allowed));
    }

    /// Sends the composer text and the uploaded attachments of `session_id`. Never retried: an
    /// uncertain outcome blocks the next send until [`Self::acknowledge_uncertain_send`].
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]; check `delivery_uncertain`.
    pub async fn send_message(
        &self,
        session_id: String,
        text: String,
    ) -> Result<MessageSent, CoreError> {
        let sent = self.inner.sessions.send_message(&session_id, &text).await;
        // A refused send's working state is gone by the time it answers.
        self.events_published().await;
        let sent = sent.map_err(CoreError::from)?;
        if self.inner.demo.is_some() {
            self.inner.post(Msg::DemoKick);
        }
        Ok(MessageSent {
            queued: sent.submission.queued,
            item_id: sent.submission.item_id,
            pending_id: sent.submission.pending_id,
            draft: sent.draft,
        })
    }

    /// Sends like [`Self::send_message`], with the `@`-tagged workspace `paths` as marker lines
    /// ahead of the text (worded for `harness`). The composer keeps only `text`.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]; check `delivery_uncertain`.
    pub async fn send_message_mentioning(
        &self,
        session_id: String,
        text: String,
        harness: Option<String>,
        paths: Vec<String>,
    ) -> Result<MessageSent, CoreError> {
        let sent = self
            .inner
            .sessions
            .send_message_mentioning(&session_id, &text, harness.as_deref(), &paths)
            .await;
        self.events_published().await;
        let sent = sent.map_err(CoreError::from)?;
        if self.inner.demo.is_some() {
            self.inner.post(Msg::DemoKick);
        }
        Ok(MessageSent {
            queued: sent.submission.queued,
            item_id: sent.submission.item_id,
            pending_id: sent.submission.pending_id,
            draft: sent.draft,
        })
    }

    /// Cancels the session's active turn.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`].
    pub async fn interrupt(&self, session_id: String) -> Result<(), CoreError> {
        self.inner
            .sessions
            .interrupt(&session_id)
            .await
            .map_err(CoreError::from)
    }

    /// Answers a decision card on the dedicated resolve route.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`] (kind `Decision` when the answer does not fit the card).
    pub async fn resolve_decision(
        &self,
        session_id: String,
        decision_id: String,
        response: DecisionResponse,
    ) -> Result<(), CoreError> {
        self.inner
            .sessions
            .resolve_decision(&session_id, &decision_id, &response.into())
            .await
            .map_err(CoreError::from)
    }

    /// The decisions `session_id` is waiting on now, read fresh from the server whether or not
    /// the session is open. Check a request shown outside the app (a notification) against it
    /// before acting; [`Self::resolve_decision`] re-checks again before it writes.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`].
    pub async fn pending_decisions(
        &self,
        session_id: String,
    ) -> Result<Vec<DecisionCard>, CoreError> {
        let decisions = self
            .inner
            .sessions
            .pending_decisions(&session_id)
            .await
            .map_err(CoreError::from)?;
        Ok(decisions
            .into_iter()
            .map(|decision| DecisionCard::from_core(decision, false))
            .collect())
    }

    /// The composer text the core tracks for `session_id`.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`] when not connected.
    pub fn composer_text(&self, session_id: String) -> Result<String, CoreError> {
        self.inner
            .sessions
            .composer_text(&session_id)
            .map_err(CoreError::from)
    }

    /// Records the composer text, so a send that completes later keeps newer text.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`] when not connected.
    pub fn update_composer(&self, session_id: String, text: String) -> Result<(), CoreError> {
        self.inner
            .sessions
            .update_composer(&session_id, &text)
            .map_err(CoreError::from)
    }

    /// Stages a file in `session_id`'s draft; returns its id. Archives, Office documents and
    /// databases go as files under the server's filesystem policy ([`Self::attachment_policy`]).
    ///
    /// # Errors
    ///
    /// [`CoreError::Attachment`] for a file type or size the server will not take,
    /// [`CoreError::Session`] for draft limits.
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
    /// [`CoreError::Session`].
    pub fn remove_attachment(&self, session_id: String, item_id: u64) -> Result<(), CoreError> {
        let item = self.inner.draft_item(&session_id, item_id)?;
        self.inner
            .sessions
            .remove_attachment(&session_id, item)
            .map_err(CoreError::from)
    }

    /// `session_id`'s staged files.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`] when not connected.
    pub fn attachment_draft(&self, session_id: String) -> Result<AttachmentDraft, CoreError> {
        self.inner
            .sessions
            .attachment_draft(&session_id)
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// Reads a projected message-image reference or a file of `session_id` on this server.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`] (kind `Preview` for a reference that is not a session file, a
    /// refused media type or size, or a refused status; or the read errors).
    pub async fn attachment_preview(
        &self,
        session_id: String,
        reference: String,
    ) -> Result<AttachmentPreview, CoreError> {
        self.inner
            .sessions
            .attachment_preview(&session_id, &reference)
            .await
            .map(|preview| AttachmentPreview {
                data: preview.data,
                file_extension: preview.file_extension.to_owned(),
            })
            .map_err(CoreError::from)
    }

    /// Uploads one staged file. Never uploads a file twice.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`] (kind `Upload` or `Draft`).
    pub async fn upload_attachment(
        &self,
        session_id: String,
        item_id: u64,
    ) -> Result<(), CoreError> {
        let item = self.inner.draft_item(&session_id, item_id)?;
        let boundary = self.inner.upload_boundary(item_id)?;
        self.inner
            .sessions
            .upload_attachment(&session_id, item, &boundary)
            .await
            .map(|_| ())
            .map_err(CoreError::from)
    }

    /// Uploads one staged file to a session just created with `create_session`, before its
    /// live stream opens, for its first message. Never uploads a file twice.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`] (kind `Upload` or `Draft`).
    pub async fn upload_first_attachment(
        &self,
        session_id: String,
        item_id: u64,
    ) -> Result<(), CoreError> {
        let item = self.inner.draft_item(&session_id, item_id)?;
        let boundary = self.inner.upload_boundary(item_id)?;
        self.inner
            .sessions
            .upload_first_attachment(&session_id, item, &boundary)
            .await
            .map(|_| ())
            .map_err(CoreError::from)
    }

    /// The user reviewed an uncertain send; sending is allowed again. Returns whether anything
    /// was blocked.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`] when not connected.
    pub fn acknowledge_uncertain_send(&self, session_id: String) -> Result<bool, CoreError> {
        self.inner
            .sessions
            .acknowledge_uncertain_send(&session_id)
            .map_err(CoreError::from)
    }

    /// Whether a send to `session_id` is in flight or awaiting review.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`] when not connected.
    pub fn is_send_blocked(&self, session_id: String) -> Result<bool, CoreError> {
        self.inner
            .sessions
            .is_send_blocked(&session_id)
            .map_err(CoreError::from)
    }

    /// Stops every connection, sign-in and renewal, and the engine. The core is unusable
    /// afterwards.
    pub fn shutdown(&self) {
        self.inner.begin_generation();
        self.inner.post(Msg::Shutdown);
    }
}

/// What a username and password are for: signing in, or creating the account first.
pub(crate) enum PasswordFlow {
    SignIn,
    Create(AccountCreation),
}

impl ClientCore {
    /// Sends the password request for `flow`, saves the credential it answers and connects.
    /// A refusal returns the phase to `SignInRequired` with the reason.
    pub(crate) async fn password_flow(
        &self,
        flow: PasswordFlow,
        username: String,
        password: String,
    ) -> Result<ConnectedServer, CoreError> {
        let inner = &self.inner;
        let generation = lock(&inner.auth).generation;
        let resolved = inner.resolved()?;
        // The password goes only to a server whose auth mode is accounts.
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
            // Leave `SigningIn` (unless a newer connect owns the phase): the sign-in screen shows
            // why the credential was not kept. The caller gets the save error either way.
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
}

impl ClientCore {
    /// The REST session client.
    pub(crate) fn sessions(&self) -> &Sessions {
        &self.inner.sessions
    }

    /// The host's wall-clock time, in ms since the Unix epoch.
    pub(crate) fn unix_ms(&self) -> u64 {
        self.inner.host.unix_ms()
    }

    /// Posts `message` to the engine.
    pub(crate) fn post(&self, message: Msg) {
        self.inner.post(message);
    }

    /// Whether this is the offline demo.
    pub(crate) fn is_demo(&self) -> bool {
        self.inner.demo.is_some()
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

    /// Waits until the saved copy's writes so far are on disk.
    #[cfg(test)]
    pub(crate) fn flush_message_cache(&self) {
        if let Some(cache) = &self.inner.cache {
            cache.flush();
        }
    }
}

/// The secure-store key the core uses for a namespace and account, for hosts that inspect or
/// migrate Keychain items.
#[must_use]
#[uniffi::export]
pub fn secure_store_namespaces() -> Vec<String> {
    vec![
        SecureStoreKey::OIDC_NAMESPACE.to_owned(),
        SecureStoreKey::ACCOUNTS_NAMESPACE.to_owned(),
        SecureStoreKey::DATABRICKS_NAMESPACE.to_owned(),
    ]
}

#[cfg(test)]
#[path = "client_tests.rs"]
mod tests;
