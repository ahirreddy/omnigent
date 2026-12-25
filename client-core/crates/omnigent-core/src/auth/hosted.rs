//! An identity-bound connection to one server: discovery, identity confirmation, and the connected state every later request checks.

use serde_json::Value;

use super::SecretString;
use super::endpoint::{ServerEndpoint, ServerIdentityScope, validate_bearer};
use super::errors::HostedAuthError;
use super::mode::{ServerInfo, SidebarRead, error_text};
use crate::http::{HttpRequest, HttpResponse, HttpTransport};
use crate::macros::{build, lut, methods, pub_consts, pub_structs};

pub_consts! {
    pub const LOCAL_USER_ID: &str = "local" => "The user id a loopback single-user server reports.";
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ConnectedServer { pub base_url: String, pub user_id: String, pub scope: ServerIdentityScope, pub single_user: bool, pub sidebar_read: SidebarRead, pub queue_message_event: bool }
    #[derive(Debug)] pub struct HostedConnection { endpoint: ServerEndpoint, bearer: Option<SecretString>, expected_user_id: Option<String>, confirmed_user_id: Option<String>, connected: bool, single_user: bool, paired_single_user: Option<bool>, generation: u64 }
}

impl HostedConnection {
    methods! {
        pub fn new(endpoint: ServerEndpoint, bearer: Option<SecretString>, expected_user_id: Option<String>) -> Result<Self, HostedAuthError> => "A disconnected connection.\n# Errors\n[`HostedAuthError::Unauthorized`] or [`HostedAuthError::IdentityUnavailable`]." {
            if let Some(bearer) = &bearer { validate_bearer(bearer.expose())?; }
            if expected_user_id.as_deref().is_some_and(|id| id.trim().is_empty()) { return Err(HostedAuthError::IdentityUnavailable); }
            Ok(build! { Self { endpoint, bearer, expected_user_id, confirmed_user_id: None, connected: false, single_user: false, paired_single_user: None, generation: 0 } })
        }
        pub(crate) fn paired(endpoint: ServerEndpoint, user_id: String, single_user: bool) -> Result<Self, HostedAuthError> {
            if single_user && !endpoint.is_loopback_http() { return Err(HostedAuthError::UnsupportedAuthentication); }
            let mut conn = Self::new(endpoint, None, Some(user_id))?;
            conn.paired_single_user = Some(single_user);
            Ok(conn)
        }
        pub(crate) const fn is_paired(&self) -> bool { self.paired_single_user.is_some() }
        #[must_use] pub const fn endpoint(&self) -> &ServerEndpoint => "The endpoint." { &self.endpoint }
        #[must_use] pub const fn is_connected(&self) -> bool => "Whether `connect` succeeded and no later request ended the connection." { self.connected }
        #[must_use] pub const fn is_single_user(&self) -> bool => "Whether the connection is to the explicit single-user runtime." { self.connected && self.single_user }
        const fn expects_single_user(&self) -> bool { self.bearer.is_none() && self.endpoint.is_loopback_http() }
        #[must_use] pub const fn generation(&self) -> u64 => "Bumped by every connect and disconnect; results from an older generation are stale." { self.generation }
        pub const fn disconnect(&mut self) => "Ends the connection. The confirmed identity stays pinned for the next connect." { self.generation = self.generation.wrapping_add(1); self.connected = false; }
        pub fn request(&self, method: &str, path: &str, query: &[(&str, &str)], accept: &str) -> Result<HttpRequest, HostedAuthError> => "A request for an API route on the connected server.\n# Errors\n[`HostedAuthError::NotConnected`] or [`ServerEndpoint::request_with`]'s errors." {
            if !self.connected { return Err(HostedAuthError::NotConnected); }
            self.build_request(method, path, query, accept)
        }
        pub fn websocket_url(&self, path: &str, query: &[(&str, &str)]) -> Result<String, HostedAuthError> => "The WebSocket URL for a route on the connected server.\n# Errors\n[`HostedAuthError::NotConnected`] or [`ServerEndpoint::websocket_url`]'s errors." {
            if !self.connected { return Err(HostedAuthError::NotConnected); }
            self.endpoint.websocket_url(path, query)
        }
        pub fn rotate_bearer(&mut self, bearer: SecretString) -> Result<(), HostedAuthError> => "Replaces the bearer with a renewed one for the same identity, without reconnecting.\n# Errors\n[`HostedAuthError::NotConnected`], [`HostedAuthError::UnsupportedAuthentication`], or [`HostedAuthError::Unauthorized`]." {
            if !self.connected { return Err(HostedAuthError::NotConnected); }
            if self.bearer.is_none() { return Err(HostedAuthError::UnsupportedAuthentication); }
            validate_bearer(bearer.expose())?;
            self.bearer = Some(bearer);
            Ok(())
        }
        #[must_use] pub fn authorization(&self) -> Option<SecretString> => "The `Authorization` header value, when this connection carries a bearer." {
            self.bearer.as_ref().map(|b| SecretString::new(format!("Bearer {}", b.expose())))
        }
        fn build_request(&self, method: &str, path: &str, query: &[(&str, &str)], accept: &str) -> Result<HttpRequest, HostedAuthError> {
            self.endpoint.request_with(method, path, query, accept, self.bearer.as_ref())
        }
    }

    /// Runs discovery and identity confirmation.
    /// # Errors
    /// [`HostedAuthError`].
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

    /// As [`Self::connect`], with the server's `/v1/info` when the caller read it a moment ago.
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
            let r = transport
                .send(self.build_request("GET", "/v1/info", &[], "application/json")?)
                .await?;
            ServerInfo::from_json(&self.checked(&r)?.body)?
        };
        let single_user = self
            .paired_single_user
            .unwrap_or_else(|| self.expects_single_user());
        if single_user {
            if !info.is_pure_single_user() {
                return Err(HostedAuthError::UnsupportedAuthentication);
            }
        } else if self.bearer.is_none() && !self.is_paired() {
            return Err(HostedAuthError::Unauthorized { reason: None });
        } else if info.is_pure_single_user() {
            return Err(HostedAuthError::UnsupportedAuthentication);
        }
        let me_resp = transport
            .send(self.build_request("GET", "/v1/me", &[], "application/json")?)
            .await?;
        let me: Value = serde_json::from_slice(&self.checked(&me_resp)?.body).map_err(|e| {
            HostedAuthError::MalformedResponse {
                detail: format!("/v1/me: {e}"),
            }
        })?;
        let user_id = me
            .get("user_id")
            .and_then(Value::as_str)
            .filter(|id| !id.trim().is_empty() && (!single_user || *id == LOCAL_USER_ID))
            .ok_or(HostedAuthError::IdentityUnavailable)?
            .to_owned();
        if self
            .expected_user_id
            .as_ref()
            .is_some_and(|e| *e != user_id)
            || self
                .confirmed_user_id
                .as_ref()
                .is_some_and(|c| *c != user_id)
        {
            return Err(HostedAuthError::IdentityMismatch);
        }
        self.confirmed_user_id = Some(user_id.clone());
        self.connected = true;
        self.single_user = single_user;
        Ok(build! { ConnectedServer {
            base_url: self.endpoint.base_url().to_owned(), scope: self.endpoint.identity_scope(&user_id), user_id,
            single_user, sidebar_read: info.sidebar_read, queue_message_event: info.session_event_types.iter().any(|k| k == "queue_message"),
        } })
    }

    /// Applies the auth-relevant status policy to a response: a `401` ends the connection.
    /// # Errors
    /// [`HostedAuthError`].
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
    /// [`HostedAuthError`].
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
        let resp = transport
            .send(self.request("GET", path, query, "application/json")?)
            .await?;
        let resp = self.check_response(&resp)?;
        serde_json::from_slice(&resp.body).map_err(|e| HostedAuthError::MalformedResponse {
            detail: format!("{path}: {e}"),
        })
    }

    #[allow(
        clippy::unused_self,
        reason = "kept a method so connect and check_response share one policy"
    )]
    fn checked<'r>(&self, response: &'r HttpResponse) -> Result<&'r HttpResponse, HostedAuthError> {
        lut! { response.status;
            200..=299 => Ok(response);
            300..=399 => Err(HostedAuthError::RedirectNotAllowed);
            401 => Err(HostedAuthError::Unauthorized { reason: error_text(&response.body) });
            403 => Err(HostedAuthError::Forbidden);
            status => Err(HostedAuthError::HttpStatus { status });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::endpoint::DATABRICKS_ORG_HEADER;
    use crate::auth::testing::{ScriptedTransport, WORKSPACE_DOMAIN, header};
    use crate::testing::{chk, eqs};
    use futures::executor::block_on;
    const MOUNT: &str = "/api/2.0/omnigent";
    const TOKEN: &str = "fixture-token-not-a-real-credential";
    const HOSTED_INFO: &str = r#"{"single_user":false,"accounts_enabled":false}"#;
    const LOCAL_INFO: &str = r#"{"single_user":true,"accounts_enabled":false}"#;
    methods! {
        fn hosted() -> ServerEndpoint { ServerEndpoint::new(&format!("https://127.0.0.1:8443{MOUNT}")).unwrap() }
        #[test] fn connect_rotation_revocation_pinning_and_org_routing() {
            use HostedAuthError as E;
            let t = ScriptedTransport::new();
            t.json(200, LOCAL_INFO).json(200, r#"{"user_id":"local"}"#);
            let ep = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
            let mut local = HostedConnection::new(ep.clone(), None, None).unwrap();
            let t_bad = ScriptedTransport::new(); t_bad.json(200, HOSTED_INFO);
            let mut c_bad = HostedConnection::new(ep, None, None).unwrap();
            let th = ScriptedTransport::new();
            th.json(200, HOSTED_INFO).json(200, r#"{"user_id":"alice"}"#).json(401, "{}").json(200, HOSTED_INFO).json(200, r#"{"user_id":"bob"}"#);
            let mut conn = HostedConnection::new(hosted(), Some(SecretString::new(TOKEN)), None).unwrap();
            eqs! {
                block_on(local.connect(&t)).unwrap().user_id => "local";
                local.rotate_bearer(SecretString::new("t")) => Err(E::UnsupportedAuthentication);
                block_on(c_bad.connect(&t_bad)) => Err(E::UnsupportedAuthentication);
                conn.rotate_bearer(SecretString::new("r")) => Err(E::NotConnected);
                block_on(conn.connect(&th)).unwrap().user_id => "alice";
            }
            conn.rotate_bearer(SecretString::new("renewed")).unwrap();
            eqs! { block_on(conn.get_json(&th, "/v1/sessions", &[])) => Err(E::Unauthorized { reason: None }); (conn.is_connected(), block_on(conn.connect(&th))) => (false, Err(E::IdentityMismatch)); }
            let ep_org = ServerEndpoint::new(&format!("https://fixture.cloud.{WORKSPACE_DOMAIN}:8443{MOUNT}?o=123")).unwrap();
            let to = ScriptedTransport::new();
            to.json(200, HOSTED_INFO).json(200, r#"{"user_id":"alice"}"#).json(403, "{}").json(200, "bad");
            let mut co = HostedConnection::new(ep_org, Some(SecretString::new(TOKEN)), None).unwrap();
            block_on(co.connect(&to)).unwrap();
            eqs! { header(&to.take()[0], DATABRICKS_ORG_HEADER) => Some("123"); block_on(co.get_json(&to, "/v1/x", &[])) => Err(E::Forbidden); }
            chk! { block_on(co.get_json(&to, "/v1/x", &[])) => Err(E::MalformedResponse { .. }); }
        }
    }
}
