//! An identity-bound connection to one server: discovery, identity confirmation, and the connected state every later request checks.

use serde_json::Value;

use super::SecretString;
use super::endpoint::{ServerEndpoint, ServerIdentityScope, validate_bearer};
use super::errors::HostedAuthError;
use super::mode::{ServerInfo, SidebarRead, error_text};
use crate::http::{HttpRequest, HttpResponse, HttpTransport};
use crate::macros::pub_structs;

/// The user id a loopback single-user server reports.
pub const LOCAL_USER_ID: &str = "local";

pub_structs! {
    /// What a successful connect confirmed.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct ConnectedServer {
        pub base_url: String => "The canonical API root.",
        pub user_id: String => "The confirmed user id.",
        pub scope: ServerIdentityScope => "The account scope for per-account state.",
        pub single_user: bool => "The connection is to the explicit single-user runtime, without credentials.",
        pub sidebar_read: SidebarRead => "The server can return the initial sidebar in one read.",
        pub queue_message_event: bool => "The server protocol accepts queue events; each session still advertises its own modes.",
    }
    /// A connection to one server with fixed credentials.
    #[derive(Debug)]
    pub struct HostedConnection {
        endpoint: ServerEndpoint,
        bearer: Option<SecretString>,
        expected_user_id: Option<String>,
        confirmed_user_id: Option<String>,
        connected: bool,
        single_user: bool,
        paired_single_user: Option<bool>,
        generation: u64,
    }
}

impl HostedConnection {
    /// A disconnected connection.
    /// # Errors
    /// [`HostedAuthError::Unauthorized`] for an invalid bearer and [`HostedAuthError::IdentityUnavailable`] for a blank expected user id.
    pub fn new(
        endpoint: ServerEndpoint,
        bearer: Option<SecretString>,
        expected_user_id: Option<String>,
    ) -> Result<Self, HostedAuthError> {
        if let Some(bearer) = &bearer {
            validate_bearer(bearer.expose())?;
        }
        if expected_user_id
            .as_deref()
            .is_some_and(|id| id.trim().is_empty())
        {
            return Err(HostedAuthError::IdentityUnavailable);
        }
        Ok(Self {
            endpoint,
            bearer,
            expected_user_id,
            confirmed_user_id: None,
            connected: false,
            single_user: false,
            paired_single_user: None,
            generation: 0,
        })
    }

    pub(crate) fn paired(
        endpoint: ServerEndpoint,
        user_id: String,
        single_user: bool,
    ) -> Result<Self, HostedAuthError> {
        if single_user && !endpoint.is_loopback_http() {
            return Err(HostedAuthError::UnsupportedAuthentication);
        }
        let mut connection = Self::new(endpoint, None, Some(user_id))?;
        connection.paired_single_user = Some(single_user);
        Ok(connection)
    }

    pub(crate) const fn is_paired(&self) -> bool {
        self.paired_single_user.is_some()
    }

    /// The endpoint.
    #[must_use]
    pub const fn endpoint(&self) -> &ServerEndpoint {
        &self.endpoint
    }

    /// Whether `connect` succeeded and no later request ended the connection.
    #[must_use]
    pub const fn is_connected(&self) -> bool {
        self.connected
    }

    /// Whether the connection is to the explicit single-user runtime: no bearer, a loopback `http://` root, and a server that confirmed it is single-user.
    #[must_use]
    pub const fn is_single_user(&self) -> bool {
        self.connected && self.single_user
    }

    const fn expects_single_user(&self) -> bool {
        self.bearer.is_none() && self.endpoint.is_loopback_http()
    }

    /// Bumped by every connect and disconnect; results from an older generation are stale.
    #[must_use]
    pub const fn generation(&self) -> u64 {
        self.generation
    }

    /// Ends the connection. The confirmed identity stays pinned for the next connect.
    pub const fn disconnect(&mut self) {
        self.generation = self.generation.wrapping_add(1);
        self.connected = false;
    }

    /// Runs discovery and identity confirmation.
    /// # Errors
    /// [`HostedAuthError::UnsupportedAuthentication`], [`HostedAuthError::Unauthorized`] (no bearer for a hosted server, or a `401`), [`HostedAuthError::IdentityUnavailable`], [`HostedAuthError::IdentityMismatch`], and the response and transport errors of the two requests.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn connect<T: HttpTransport>(
        &mut self,
        transport: &T,
    ) -> Result<ConnectedServer, HostedAuthError> {
        self.connect_knowing(transport, None).await
    }

    /// As [`Self::connect`], with the server's `/v1/info` when the caller read it a moment ago: then only `/v1/me` is read.
    /// # Errors
    /// As [`Self::connect`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn connect_knowing<T: HttpTransport>(
        &mut self,
        transport: &T,
        info: Option<ServerInfo>,
    ) -> Result<ConnectedServer, HostedAuthError> {
        self.disconnect();
        let info = if let Some(info) = info {
            info
        } else {
            let info_response = transport
                .send(self.build_request("GET", "/v1/info", &[], "application/json")?)
                .await?;
            ServerInfo::from_json(&self.checked(&info_response)?.body)?
        };
        let single_user = self
            .paired_single_user
            .unwrap_or_else(|| self.expects_single_user());
        if single_user {
            if !info.is_pure_single_user() {
                return Err(HostedAuthError::UnsupportedAuthentication);
            }
        } else {
            if self.bearer.is_none() && !self.is_paired() {
                return Err(HostedAuthError::Unauthorized { reason: None });
            }
            if info.is_pure_single_user() {
                return Err(HostedAuthError::UnsupportedAuthentication);
            }
        }
        let me_response = transport
            .send(self.build_request("GET", "/v1/me", &[], "application/json")?)
            .await?;
        let me: Value =
            serde_json::from_slice(&self.checked(&me_response)?.body).map_err(|error| {
                HostedAuthError::MalformedResponse {
                    detail: format!("/v1/me: {error}"),
                }
            })?;
        let user_id = me
            .get("user_id")
            .and_then(Value::as_str)
            .filter(|id| !id.trim().is_empty())
            .filter(|id| !single_user || *id == LOCAL_USER_ID)
            .ok_or(HostedAuthError::IdentityUnavailable)?
            .to_owned();
        if self
            .expected_user_id
            .as_ref()
            .is_some_and(|expected| *expected != user_id)
            || self
                .confirmed_user_id
                .as_ref()
                .is_some_and(|confirmed| *confirmed != user_id)
        {
            return Err(HostedAuthError::IdentityMismatch);
        }
        self.confirmed_user_id = Some(user_id.clone());
        self.connected = true;
        self.single_user = single_user;
        Ok(ConnectedServer {
            base_url: self.endpoint.base_url().to_owned(),
            scope: self.endpoint.identity_scope(&user_id),
            user_id,
            single_user,
            sidebar_read: info.sidebar_read,
            queue_message_event: info
                .session_event_types
                .iter()
                .any(|kind| kind == "queue_message"),
        })
    }

    /// A request for an API route on the connected server.
    /// # Errors
    /// [`HostedAuthError::NotConnected`] before `connect` or after the connection ended, then [`ServerEndpoint::request_with`]'s errors.
    pub fn request(
        &self,
        method: &str,
        path: &str,
        query: &[(&str, &str)],
        accept: &str,
    ) -> Result<HttpRequest, HostedAuthError> {
        if !self.connected {
            return Err(HostedAuthError::NotConnected);
        }
        self.build_request(method, path, query, accept)
    }

    /// The WebSocket URL for a route on the connected server; the bearer goes in the handshake's `Authorization` header (see [`HostedConnection::authorization`]).
    /// # Errors
    /// [`HostedAuthError::NotConnected`], then [`ServerEndpoint::websocket_url`]'s errors.
    pub fn websocket_url(
        &self,
        path: &str,
        query: &[(&str, &str)],
    ) -> Result<String, HostedAuthError> {
        if !self.connected {
            return Err(HostedAuthError::NotConnected);
        }
        self.endpoint.websocket_url(path, query)
    }

    /// Replaces the bearer with a renewed one for the same identity, without reconnecting: the connection, its generation and its confirmed user id stay, and every request built from now on carries `bearer`.
    /// # Errors
    /// [`HostedAuthError::NotConnected`] unless connected; [`HostedAuthError::UnsupportedAuthentication`] for a connection that never carried a bearer (the single-user runtime); [`HostedAuthError::Unauthorized`] for a bearer that cannot be sent.
    pub fn rotate_bearer(&mut self, bearer: SecretString) -> Result<(), HostedAuthError> {
        if !self.connected {
            return Err(HostedAuthError::NotConnected);
        }
        if self.bearer.is_none() {
            return Err(HostedAuthError::UnsupportedAuthentication);
        }
        validate_bearer(bearer.expose())?;
        self.bearer = Some(bearer);
        Ok(())
    }

    /// The `Authorization` header value, when this connection carries a bearer.
    #[must_use]
    pub fn authorization(&self) -> Option<SecretString> {
        self.bearer
            .as_ref()
            .map(|bearer| SecretString::new(format!("Bearer {}", bearer.expose())))
    }

    /// Applies the auth-relevant status policy to a response for this connection: a `401` ends the connection.
    /// # Errors
    /// [`HostedAuthError::RedirectNotAllowed`] for a 3xx, [`HostedAuthError::Unauthorized`] for a `401`, [`HostedAuthError::Forbidden`] for a `403`, [`HostedAuthError::HttpStatus`] for any other non-2xx.
    pub fn check_response<'r>(
        &mut self,
        response: &'r HttpResponse,
    ) -> Result<&'r HttpResponse, HostedAuthError> {
        if response.status == 401 {
            self.disconnect();
        }
        self.checked(response)
    }

    /// `GET path` and decode JSON, with the connected-state and status policy applied.
    /// # Errors
    /// See [`HostedConnection::request`] and [`HostedConnection::check_response`]; [`HostedAuthError::MalformedResponse`] for a body that is not JSON.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn get_json<T: HttpTransport>(
        &mut self,
        transport: &T,
        path: &str,
        query: &[(&str, &str)],
    ) -> Result<Value, HostedAuthError> {
        let request = self.request("GET", path, query, "application/json")?;
        let response = transport.send(request).await?;
        let response = self.check_response(&response)?;
        serde_json::from_slice(&response.body).map_err(|error| HostedAuthError::MalformedResponse {
            detail: format!("{path}: {error}"),
        })
    }

    fn build_request(
        &self,
        method: &str,
        path: &str,
        query: &[(&str, &str)],
        accept: &str,
    ) -> Result<HttpRequest, HostedAuthError> {
        self.endpoint
            .request_with(method, path, query, accept, self.bearer.as_ref())
    }

    #[allow(
        clippy::unused_self,
        reason = "kept a method so connect and check_response share one policy"
    )]
    fn checked<'r>(&self, response: &'r HttpResponse) -> Result<&'r HttpResponse, HostedAuthError> {
        match response.status {
            200..=299 => Ok(response),
            300..=399 => Err(HostedAuthError::RedirectNotAllowed),
            401 => Err(HostedAuthError::Unauthorized {
                reason: error_text(&response.body),
            }),
            403 => Err(HostedAuthError::Forbidden),
            status => Err(HostedAuthError::HttpStatus { status }),
        }
    }
}

#[cfg(test)]
mod tests {
    use futures::executor::block_on;

    use super::*;
    use crate::auth::endpoint::DATABRICKS_ORG_HEADER;
    use crate::auth::testing::{ScriptedTransport, WORKSPACE_DOMAIN, header};

    const MOUNT: &str = "/api/2.0/omnigent";
    const TOKEN: &str = "fixture-token-not-a-real-credential";
    const HOSTED_INFO: &str = r#"{"single_user":false,"accounts_enabled":false}"#;
    const LOCAL_INFO: &str = r#"{"single_user":true,"accounts_enabled":false}"#;

    fn hosted() -> ServerEndpoint {
        ServerEndpoint::new(&format!("https://127.0.0.1:8443{MOUNT}")).unwrap()
    }

    #[test]
    fn connect_rotation_revocation_pinning_and_org_routing() {
        use HostedAuthError as E;

        let t = ScriptedTransport::new();
        t.json(200, LOCAL_INFO).json(200, r#"{"user_id":"local"}"#);
        let ep = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
        let mut local = HostedConnection::new(ep.clone(), None, None).unwrap();
        assert_eq!(block_on(local.connect(&t)).unwrap().user_id, "local");
        assert_eq!(
            local.rotate_bearer(SecretString::new("t")),
            Err(E::UnsupportedAuthentication)
        );

        let t_bad = ScriptedTransport::new();
        t_bad.json(200, HOSTED_INFO);
        let mut c_bad = HostedConnection::new(ep, None, None).unwrap();
        assert_eq!(
            block_on(c_bad.connect(&t_bad)),
            Err(E::UnsupportedAuthentication)
        );

        let t = ScriptedTransport::new();
        t.json(200, HOSTED_INFO)
            .json(200, r#"{"user_id":"alice"}"#)
            .json(401, "{}")
            .json(200, HOSTED_INFO)
            .json(200, r#"{"user_id":"bob"}"#);
        let mut conn =
            HostedConnection::new(hosted(), Some(SecretString::new(TOKEN)), None).unwrap();
        assert_eq!(
            conn.rotate_bearer(SecretString::new("r")),
            Err(E::NotConnected)
        );
        assert_eq!(block_on(conn.connect(&t)).unwrap().user_id, "alice");
        conn.rotate_bearer(SecretString::new("renewed")).unwrap();
        assert_eq!(
            block_on(conn.get_json(&t, "/v1/sessions", &[])),
            Err(E::Unauthorized { reason: None })
        );
        assert!(!conn.is_connected());
        assert_eq!(block_on(conn.connect(&t)), Err(E::IdentityMismatch));

        let ep_org = ServerEndpoint::new(&format!(
            "https://fixture.cloud.{WORKSPACE_DOMAIN}:8443{MOUNT}?o=123"
        ))
        .unwrap();
        let to = ScriptedTransport::new();
        to.json(200, HOSTED_INFO)
            .json(200, r#"{"user_id":"alice"}"#)
            .json(403, "{}")
            .json(200, "bad");
        let mut co = HostedConnection::new(ep_org, Some(SecretString::new(TOKEN)), None).unwrap();
        block_on(co.connect(&to)).unwrap();
        assert_eq!(header(&to.take()[0], DATABRICKS_ORG_HEADER), Some("123"));
        assert_eq!(block_on(co.get_json(&to, "/v1/x", &[])), Err(E::Forbidden));
        assert!(matches!(
            block_on(co.get_json(&to, "/v1/x", &[])),
            Err(E::MalformedResponse { .. })
        ));
    }
}
