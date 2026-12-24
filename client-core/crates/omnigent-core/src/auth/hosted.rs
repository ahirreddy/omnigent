//! An identity-bound connection to one server: discovery, identity confirmation, and the
//! connected state every later request checks.
//!
//! Port of the connect path of `NativeLab`'s `LocalServerSessionClient`:
//!
//! 1. `GET /v1/info`. A connection without a bearer to a loopback `http://` root expects the
//!    pure single-user runtime and fails closed on anything else. Every other connection needs a
//!    bearer, and a single-user-only answer there is rejected (it would be mistaken for bearer
//!    auth). Which of the two to open is the caller's choice from the server's auth mode
//!    ([`super::mode::resolve_mode`]); loopback alone does not imply single-user, so an accounts
//!    or OIDC server on `127.0.0.1` connects with its bearer like any other.
//! 2. `GET /v1/me`. The `user_id` must be non-blank (`local` for single-user), equal to the
//!    expected account when one is saved, and equal to the identity confirmed by an earlier
//!    connect (reconnect pinning).
//!
//! Credentials and identity are fixed for the connection's lifetime; switch accounts with a new
//! [`HostedConnection`]. A `401` on any request ends the connection, and later requests fail
//! with [`HostedAuthError::NotConnected`] before reaching the network.

use serde_json::Value;

use super::SecretString;
use super::endpoint::{ServerEndpoint, ServerIdentityScope, validate_bearer};
use super::errors::HostedAuthError;
use super::mode::{ServerInfo, SidebarRead, error_text};
use crate::http::{HttpRequest, HttpResponse, HttpTransport};

/// The user id a loopback single-user server reports.
pub const LOCAL_USER_ID: &str = "local";

/// What a successful connect confirmed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConnectedServer {
    /// The canonical API root.
    pub base_url: String,
    /// The confirmed user id.
    pub user_id: String,
    /// The account scope for per-account state.
    pub scope: ServerIdentityScope,
    /// The connection is to the explicit single-user runtime, without credentials.
    pub single_user: bool,
    /// The server can return the initial sidebar in one read.
    pub sidebar_read: SidebarRead,
    /// The server protocol accepts queue events; each session still advertises its own modes.
    pub queue_message_event: bool,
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
    /// The paired transport supplies the Mac's authentication, including for a hosted server.
    paired_single_user: Option<bool>,
    generation: u64,
}

impl HostedConnection {
    /// A disconnected connection.
    ///
    /// # Errors
    ///
    /// [`HostedAuthError::Unauthorized`] for an invalid bearer and
    /// [`HostedAuthError::IdentityUnavailable`] for a blank expected user id.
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

    /// Whether the connection is to the explicit single-user runtime: no bearer, a loopback
    /// `http://` root, and a server that confirmed it is single-user. `false` until connected.
    #[must_use]
    pub const fn is_single_user(&self) -> bool {
        self.connected && self.single_user
    }

    /// Whether this connection opens as single-user: no bearer to a loopback `http://` root.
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
    ///
    /// # Errors
    ///
    /// [`HostedAuthError::UnsupportedAuthentication`], [`HostedAuthError::Unauthorized`] (no
    /// bearer for a hosted server, or a `401`), [`HostedAuthError::IdentityUnavailable`],
    /// [`HostedAuthError::IdentityMismatch`], and the response and transport errors of the two
    /// requests. The connection stays disconnected on any error.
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

    /// As [`Self::connect`], with the server's `/v1/info` when the caller read it a moment ago:
    /// then only `/v1/me` is read.
    ///
    /// # Errors
    ///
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
    ///
    /// # Errors
    ///
    /// [`HostedAuthError::NotConnected`] before `connect` or after the connection ended, then
    /// [`ServerEndpoint::request_with`]'s errors.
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

    /// The WebSocket URL for a route on the connected server; the bearer goes in the handshake's
    /// `Authorization` header (see [`HostedConnection::authorization`]).
    ///
    /// # Errors
    ///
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

    /// Replaces the bearer with a renewed one for the same identity, without reconnecting: the
    /// connection, its generation and its confirmed user id stay, and every request built from
    /// now on carries `bearer`. Requests already sent keep the bearer they were built with.
    ///
    /// # Errors
    ///
    /// [`HostedAuthError::NotConnected`] unless connected; [`HostedAuthError::UnsupportedAuthentication`]
    /// for a connection that never carried a bearer (the single-user runtime);
    /// [`HostedAuthError::Unauthorized`] for a bearer that cannot be sent. Nothing changes on
    /// error.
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

    /// Applies the auth-relevant status policy to a response for this connection: a `401` ends
    /// the connection.
    ///
    /// # Errors
    ///
    /// [`HostedAuthError::RedirectNotAllowed`] for a 3xx, [`HostedAuthError::Unauthorized`] for a
    /// `401`, [`HostedAuthError::Forbidden`] for a `403`, [`HostedAuthError::HttpStatus`] for
    /// any other non-2xx.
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
    ///
    /// # Errors
    ///
    /// See [`HostedConnection::request`] and [`HostedConnection::check_response`];
    /// [`HostedAuthError::MalformedResponse`] for a body that is not JSON.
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
    use crate::auth::testing::{ScriptedTransport, WORKSPACE_DOMAIN, fixture, header};

    const MOUNT: &str = "/api/2.0/omnigent";
    const TOKEN: &str = "fixture-token-not-a-real-credential";

    fn envelopes(path: &str) -> Vec<(u16, String)> {
        let text = fixture(path);
        let values: Vec<Value> = if std::path::Path::new(path)
            .extension()
            .is_some_and(|ext| ext.eq_ignore_ascii_case("jsonl"))
        {
            text.lines()
                .filter(|line| !line.trim().is_empty())
                .map(|line| serde_json::from_str(line).unwrap())
                .collect()
        } else {
            vec![serde_json::from_str(&text).unwrap()]
        };
        values
            .iter()
            .map(|v| {
                (
                    u16::try_from(v["status"].as_u64().unwrap()).unwrap(),
                    v["response"].to_string(),
                )
            })
            .collect()
    }

    fn script(transport: &ScriptedTransport, path: &str) {
        for (status, body) in envelopes(path) {
            transport.json(status, &body);
        }
    }

    fn hosted() -> ServerEndpoint {
        ServerEndpoint::new(&format!("https://127.0.0.1:8443{MOUNT}")).unwrap()
    }

    #[allow(clippy::unnecessary_wraps, reason = "matches HostedConnection::new")]
    fn bearer() -> Option<SecretString> {
        Some(SecretString::new(TOKEN))
    }

    #[test]
    fn local_connect_verifies_identity_and_fails_closed_on_unsupported_or_missing() {
        let transport = ScriptedTransport::new();
        script(
            &transport,
            "sessions/LocalServerSessionClient--_shared--info.json",
        );
        script(
            &transport,
            "sessions/LocalServerSessionClient--_shared--me.json",
        );
        let endpoint = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
        let mut conn = HostedConnection::new(endpoint.clone(), None, None).unwrap();
        let info = block_on(conn.connect(&transport)).unwrap();
        assert_eq!(
            (info.base_url.as_str(), info.user_id.as_str()),
            ("http://127.0.0.1:6767", "local")
        );
        assert_eq!(
            conn.rotate_bearer(SecretString::new("t")),
            Err(HostedAuthError::UnsupportedAuthentication)
        );

        for (status, body) in envelopes(
            "sessions/LocalServerSessionClient--UnsupportedAuthenticationFailsClosed.jsonl",
        ) {
            let t = ScriptedTransport::new();
            t.json(status, &body);
            let mut c = HostedConnection::new(endpoint.clone(), None, None).unwrap();
            assert_eq!(
                block_on(c.connect(&t)),
                Err(HostedAuthError::UnsupportedAuthentication)
            );
        }
        for (status, body) in envelopes(
            "sessions/LocalServerSessionClient--MissingOrDifferentIdentityFailsClosed.jsonl",
        ) {
            let t = ScriptedTransport::new();
            script(&t, "sessions/LocalServerSessionClient--_shared--info.json");
            t.json(status, &body);
            let mut c = HostedConnection::new(endpoint.clone(), None, None).unwrap();
            assert_eq!(
                block_on(c.connect(&t)),
                Err(HostedAuthError::IdentityUnavailable)
            );
        }
    }

    #[test]
    fn hosted_connect_scopes_to_mount_requires_bearer_and_rejects_single_user_fallback() {
        let transport = ScriptedTransport::new();
        script(
            &transport,
            "sessions/HostedServerAuthentication--_shared--hosted-configure.jsonl",
        );
        let mut conn = HostedConnection::new(hosted(), bearer(), Some("alice".into())).unwrap();
        let info = block_on(conn.connect(&transport)).unwrap();
        assert_eq!(info.scope, hosted().identity_scope("alice"));
        block_on(conn.get_json(&transport, "/v1/sessions", &[])).unwrap();
        for request in transport.take() {
            assert_eq!(
                header(&request, "Authorization"),
                Some(format!("Bearer {TOKEN}").as_str())
            );
            assert_eq!(header(&request, "Cookie"), None);
            assert!(
                url::Url::parse(&request.url)
                    .unwrap()
                    .path()
                    .starts_with(MOUNT)
            );
        }

        // Missing bearer fails closed; single-user fallback is never mistaken for bearer auth.
        let t = ScriptedTransport::new();
        script(
            &t,
            "sessions/HostedServerAuthentication--_shared--hosted-configure.jsonl",
        );
        assert_eq!(
            block_on(
                HostedConnection::new(hosted(), None, None)
                    .unwrap()
                    .connect(&t)
            ),
            Err(HostedAuthError::Unauthorized { reason: None })
        );
        let t = ScriptedTransport::new();
        script(
            &t,
            "sessions/HostedServerAuthentication--HostedSingleUserFallbackIsNotMistakenForBearerAuthentication.json",
        );
        assert_eq!(
            block_on(
                HostedConnection::new(hosted(), bearer(), None)
                    .unwrap()
                    .connect(&t)
            ),
            Err(HostedAuthError::UnsupportedAuthentication)
        );
    }

    #[test]
    fn bearer_rotation_401_revocation_and_disconnect_generation() {
        let transport = ScriptedTransport::new();
        transport
            .json(200, r#"{"single_user":false,"accounts_enabled":false}"#)
            .json(200, r#"{"user_id":"alice"}"#)
            .json(401, "{}");
        let mut conn = HostedConnection::new(hosted(), bearer(), None).unwrap();
        assert_eq!(
            conn.rotate_bearer(SecretString::new("renewed")),
            Err(HostedAuthError::NotConnected)
        );
        block_on(conn.connect(&transport)).unwrap();
        let generation = conn.generation();
        assert_eq!(
            conn.rotate_bearer(SecretString::new("bad token")),
            Err(HostedAuthError::Unauthorized { reason: None })
        );
        conn.rotate_bearer(SecretString::new("renewed")).unwrap();
        assert_eq!(conn.generation(), generation);
        assert_eq!(
            conn.authorization().map(|v| v.expose().to_owned()),
            Some("Bearer renewed".to_owned())
        );

        // 401 revokes connection so subsequent reads fail without network traffic.
        assert_eq!(
            block_on(conn.get_json(&transport, "/v1/sessions", &[])),
            Err(HostedAuthError::Unauthorized { reason: None })
        );
        assert!(!conn.is_connected());
        assert_eq!(
            block_on(conn.get_json(&transport, "/v1/sessions", &[])),
            Err(HostedAuthError::NotConnected)
        );

        conn.disconnect();
        assert_ne!(conn.generation(), generation);
    }

    #[test]
    fn expected_identity_and_reconnect_pinning_reject_account_mismatch() {
        assert_eq!(
            HostedConnection::new(hosted(), bearer(), Some("  ".into())).map(|_| ()),
            Err(HostedAuthError::IdentityUnavailable)
        );
        let transport = ScriptedTransport::new();
        transport
            .json(200, r#"{"single_user":false,"accounts_enabled":false}"#)
            .json(200, r#"{"user_id":"alice"}"#)
            .json(200, r#"{"single_user":false,"accounts_enabled":false}"#)
            .json(200, r#"{"user_id":"bob"}"#);
        let mut conn = HostedConnection::new(hosted(), bearer(), None).unwrap();
        block_on(conn.connect(&transport)).unwrap();
        assert_eq!(
            block_on(conn.connect(&transport)),
            Err(HostedAuthError::IdentityMismatch)
        );
        assert_eq!(
            block_on(conn.get_json(&transport, "/v1/sessions", &[])),
            Err(HostedAuthError::NotConnected)
        );
    }

    #[test]
    fn databricks_org_scoping_and_read_error_mapping() {
        let root = format!("https://fixture.cloud.{WORKSPACE_DOMAIN}:8443{MOUNT}");
        let ep1 = ServerEndpoint::new(&format!("{root}?o=123")).unwrap();
        let ep2 = ServerEndpoint::new(&format!("{root}?o=456")).unwrap();
        let t1 = ScriptedTransport::new();
        let t2 = ScriptedTransport::new();
        script(&t1, "sessions/DatabricksRouting--_shared--configure.jsonl");
        script(&t2, "sessions/DatabricksRouting--_shared--configure.jsonl");
        let mut first = HostedConnection::new(ep1, bearer(), None).unwrap();
        let mut second = HostedConnection::new(ep2, bearer(), None).unwrap();
        let info1 = block_on(first.connect(&t1)).unwrap();
        let info2 = block_on(second.connect(&t2)).unwrap();
        assert_ne!(info1.scope, info2.scope);
        for req in t1.take() {
            assert_eq!(header(&req, DATABRICKS_ORG_HEADER), Some("123"));
            assert!(
                !url::Url::parse(&req.url)
                    .unwrap()
                    .query_pairs()
                    .any(|(k, _)| k == "o")
            );
        }

        t1.json(403, "{}").json(500, "{}").json(200, "not json");
        assert!(first.websocket_url("/v1/x", &[]).is_ok());
        assert_eq!(
            block_on(first.get_json(&t1, "/v1/x", &[])),
            Err(HostedAuthError::Forbidden)
        );
        assert_eq!(
            block_on(first.get_json(&t1, "/v1/x", &[])),
            Err(HostedAuthError::HttpStatus { status: 500 })
        );
        assert!(matches!(
            block_on(first.get_json(&t1, "/v1/x", &[])),
            Err(HostedAuthError::MalformedResponse { .. })
        ));
    }
}
