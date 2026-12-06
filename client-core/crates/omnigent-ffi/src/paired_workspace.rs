//! Phone attachment and Mac-side request authorization for paired workspaces.

use omnigent_core::auth::endpoint::ServerEndpoint;
use omnigent_core::paired_workspace::PairedRequestKind as CoreKind;

use crate::client::{AuthState, ClientCore, Inner};
use crate::engine::{Link, Msg, lock};
use crate::errors::CoreError;
use crate::events::{AuthenticationMode, ConnectedServer, ConnectionPhase};
use crate::http::HttpRequest;

/// The transport the paired phone requests on the Mac.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PairedRequestKind {
    /// One HTTP response.
    Http,
    /// Live server-sent session events.
    EventStream,
    /// A live session updates or terminal socket.
    WebSocket,
}

impl From<PairedRequestKind> for CoreKind {
    fn from(kind: PairedRequestKind) -> Self {
        match kind {
            PairedRequestKind::Http => Self::Http,
            PairedRequestKind::EventStream => Self::EventStream,
            PairedRequestKind::WebSocket => Self::WebSocket,
        }
    }
}

impl Inner {
    pub(crate) fn direct_auth(&self) -> Result<std::sync::MutexGuard<'_, AuthState>, CoreError> {
        let auth = lock(&self.auth);
        if auth.paired_account.is_some() {
            return Err(CoreError::invalid_state(
                "Reconnect through the paired Mac.",
            ));
        }
        Ok(auth)
    }

    fn begin_paired_generation(&self, account_id: &str) -> Result<u64, CoreError> {
        let mut auth = lock(&self.auth);
        if matches!(self.transport, crate::runtime::CoreTransport::Demo(_))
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
            || matches!(server.mode, AuthenticationMode::Unsupported { .. })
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
                server.mode == AuthenticationMode::LocalSingleUser,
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
    /// Connect a dedicated phone core through its pinned Mac transports. The core independently
    /// confirms the advertised identity and server capabilities through those transports.
    ///
    /// # Errors
    /// Returns a connection error for a stale or inconsistent identity or an unavailable Mac.
    pub async fn connect_paired_workspace(
        &self,
        server: ConnectedServer,
    ) -> Result<ConnectedServer, CoreError> {
        let result = self.inner.attach_paired(server).await;
        self.events_published().await;
        result
    }

    /// Pin Mac sharing to the current direct account and connection.
    ///
    /// # Errors
    /// Returns a connection error when the account is unavailable.
    pub fn paired_workspace_generation(&self, account_id: String) -> Result<u64, CoreError> {
        if matches!(self.inner.transport, crate::runtime::CoreTransport::Demo(_)) {
            return Err(CoreError::invalid_state(
                "Sharing needs a connected server.",
            ));
        }
        Ok(self
            .inner
            .sessions
            .paired_workspace_generation(&account_id)?)
    }

    /// Build an authorized upstream HTTP, event stream or socket request for the Mac transport.
    /// The returned request is private to that transport. Never send it or its headers to the phone.
    ///
    /// # Errors
    /// Returns a connection or permission error for a stale link or a disallowed request.
    pub fn prepare_paired_workspace_request(
        &self,
        account_id: String,
        generation: u64,
        kind: PairedRequestKind,
        request: HttpRequest,
    ) -> Result<HttpRequest, CoreError> {
        if matches!(self.inner.transport, crate::runtime::CoreTransport::Demo(_)) {
            return Err(CoreError::invalid_state(
                "Sharing needs a connected server.",
            ));
        }
        Ok(self
            .inner
            .sessions
            .prepare_paired_workspace_request(&account_id, generation, kind.into(), request.into())?
            .into())
    }
}
