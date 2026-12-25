//! Which sign-in a server needs: host classification, `/v1/info` discovery, and the manifest.

use omnigent_protocol::{AuthMode, ManifestAuth};
use serde_json::Value;
use url::Url;

use super::endpoint::ServerEndpoint;
use super::errors::HostedAuthError;
use crate::http::{HttpRequest, HttpResponse};
use crate::macros::{build, choose, fmt, lut, methods, pub_enums, pub_structs};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum ServerAuthentication { DatabricksWorkspace, DatabricksApp, Oidc }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum SidebarRead { SeparatePages, Snapshot }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AuthenticationMode { LocalSingleUser, Accounts, Oidc, Proxy, Unsupported { mode: String } }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ServerInfo { pub single_user: bool, pub accounts_enabled: bool, pub login_url: Option<String>, pub needs_setup: bool, pub sidebar_read: SidebarRead, pub session_event_types: Vec<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct AuthenticationDiscovery { pub mode: AuthenticationMode, pub base_url: String, pub needs_setup: bool }
}

pub(crate) const WORKSPACE_DOMAINS: [&str; 2] = ["databricks.com", "azuredatabricks.net"];
pub(crate) const APPS_DOMAIN: &str = "databricksapps.com";

impl ServerAuthentication {
    methods! {
        #[must_use] pub fn for_host(host: Option<&str>) -> Self => "Classifies a host name." {
            let Some(host) = host.map(str::to_ascii_lowercase).filter(|h| !h.is_empty()) else { return Self::Oidc; };
            if WORKSPACE_DOMAINS.iter().any(|d| matches_domain(&host, d)) { Self::DatabricksWorkspace }
            else if matches_domain(&host, APPS_DOMAIN) { Self::DatabricksApp }
            else { Self::Oidc }
        }
        #[must_use] pub fn for_url(url: &Url) -> Self => "Classifies a URL by its host." { Self::for_host(url.host_str()) }
        #[must_use] pub fn for_origin(origin: Option<&str>) -> Self => "Classifies an origin or URL string." {
            origin.and_then(|o| Url::parse(o).ok()).map_or(Self::Oidc, |u| Self::for_url(&u))
        }
        #[must_use] pub const fn uses_in_web_view_auth(self) -> bool => "Only Databricks Apps keep sign-in in the web view." { matches!(self, Self::DatabricksApp) }
    }
}

impl ServerInfo {
    methods! {
        /// Decodes a `/v1/info` body.
        /// # Errors
        /// [`HostedAuthError::MalformedResponse`] when the body is not a valid info object.
        pub fn from_json(body: &[u8]) -> Result<Self, HostedAuthError> {
            let value: Value = serde_json::from_slice(body).map_err(|e| malformed(&e))?;
            let obj = value.as_object().ok_or_else(|| malformed(&"/v1/info is not an object"))?;
            let flag = |n: &str| obj.get(n).and_then(Value::as_bool).ok_or_else(|| malformed(&fmt! { "/v1/info.{n} is not a boolean" }));
            let login_url = lut! { obj.get("login_url"); None | Some(Value::Null) => None; Some(Value::String(u)) => Some(u.clone()); Some(_) => return Err(malformed(&"/v1/info.login_url is not a string")); };
            let needs_setup = lut! { obj.get("needs_setup"); None | Some(Value::Null) => false; Some(Value::Bool(v)) => *v; Some(_) => return Err(malformed(&"/v1/info.needs_setup is not a boolean")); };
            let sidebar_read = choose! { obj.get("sidebar_snapshot").and_then(Value::as_bool) == Some(true) => SidebarRead::Snapshot; SidebarRead::SeparatePages };
            Ok(build! { Self { single_user: flag("single_user")?, accounts_enabled: flag("accounts_enabled")?, login_url, needs_setup, sidebar_read, session_event_types: Self::session_event_types(&value).map(str::to_owned).collect() } })
        }
        pub(crate) fn session_event_types(info: &Value) -> impl Iterator<Item = &str> {
            info.get("session_event_types").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str)
        }
        #[must_use] pub const fn is_pure_single_user(&self) -> bool => "`single_user` with no accounts and no login URL." {
            self.single_user && !self.accounts_enabled && self.login_url.is_none()
        }
    }
}

methods! {
    fn matches_domain(host: &str, domain: &str) -> bool { host == domain || host.strip_suffix(domain).is_some_and(|p| p.ends_with('.')) }
    fn malformed(detail: &impl ToString) -> HostedAuthError { HostedAuthError::MalformedResponse { detail: detail.to_string() } }
    /// `GET /v1/info` for `endpoint`, unauthenticated.
    /// # Errors
    /// See [`ServerEndpoint::request`].
    pub fn info_request(endpoint: &ServerEndpoint) -> Result<HttpRequest, HostedAuthError> { endpoint.request("/v1/info", &[], None) }
    #[must_use] pub fn mode_from_info(endpoint: &ServerEndpoint, info: &ServerInfo) -> AuthenticationMode => "Mode derivation from `/v1/info` alone." {
        if endpoint.databricks_org_id().is_some() { AuthenticationMode::Proxy }
        else if info.accounts_enabled { AuthenticationMode::Accounts }
        else if info.login_url.as_deref() == Some("/auth/login") { AuthenticationMode::Oidc }
        else if is_local_single_user(endpoint, info) { AuthenticationMode::LocalSingleUser }
        else { AuthenticationMode::Proxy }
    }
    #[must_use] pub fn is_local_single_user(endpoint: &ServerEndpoint, info: &ServerInfo) -> bool => "Whether `info` describes single-user loopback http." {
        endpoint.is_loopback_http() && endpoint.databricks_org_id().is_none() && info.is_pure_single_user()
    }
    #[must_use] pub fn resolve_mode(endpoint: &ServerEndpoint, manifest_auth: Option<&ManifestAuth>, info: &ServerInfo) -> AuthenticationMode => "Mode from manifest `auth` or `/v1/info`." {
        if endpoint.databricks_org_id().is_some() { return AuthenticationMode::Proxy; }
        let Some(auth) = manifest_auth else { return mode_from_info(endpoint, info); };
        lut! { &auth.mode;
            AuthMode::Oidc => AuthenticationMode::Oidc;
            AuthMode::Accounts => AuthenticationMode::Accounts;
            AuthMode::None | AuthMode::Header if is_local_single_user(endpoint, info) => AuthenticationMode::LocalSingleUser;
            AuthMode::Header | AuthMode::Custom | AuthMode::None => AuthenticationMode::Proxy;
            AuthMode::Unknown { value } => AuthenticationMode::Unsupported { mode: value.clone() };
        }
    }
    /// Maps the `/v1/info` response into a discovery result.
    /// # Errors
    /// As [`info_from_response`].
    pub fn discovery_from_info_response(endpoint: &ServerEndpoint, manifest_auth: Option<&ManifestAuth>, response: &HttpResponse) -> Result<AuthenticationDiscovery, HostedAuthError> {
        Ok(discovery_from_info(endpoint, manifest_auth, &info_from_response(response)?))
    }
    /// The `/v1/info` response's auth fields.
    /// # Errors
    /// See [`check_json_response`] and [`ServerInfo::from_json`].
    pub fn info_from_response(response: &HttpResponse) -> Result<ServerInfo, HostedAuthError> {
        check_json_response(response, false)?;
        ServerInfo::from_json(&response.body)
    }
    #[must_use] pub fn discovery_from_info(endpoint: &ServerEndpoint, manifest_auth: Option<&ManifestAuth>, info: &ServerInfo) -> AuthenticationDiscovery => "Discovery result for `endpoint`." {
        build! { AuthenticationDiscovery { mode: resolve_mode(endpoint, manifest_auth, info), base_url: endpoint.base_url().to_owned(), needs_setup: info.needs_setup } }
    }
    /// Response policy for auth endpoints: 200 (and 202 when `allow_pending`) with JSON body.
    /// # Errors
    /// Redirect, unauthorized, forbidden, HTTP status, or malformed non-JSON body errors.
    pub fn check_json_response(response: &HttpResponse, allow_pending: bool) -> Result<(), HostedAuthError> {
        lut! { response.status;
            200 => {}; 202 if allow_pending => {};
            300..=399 => return Err(HostedAuthError::RedirectNotAllowed);
            401 => return Err(HostedAuthError::Unauthorized { reason: error_text(&response.body) });
            403 => return Err(HostedAuthError::Forbidden);
            status => return Err(HostedAuthError::HttpStatus { status });
        }
        let ct = response.header("Content-Type").unwrap_or_default().to_ascii_lowercase();
        let mime = ct.split(';').next().unwrap_or_default().trim();
        choose! { mime == "application/json" => Ok(()); Err(malformed(&fmt! { "expected application/json, got {mime:?}" })) }
    }
    #[must_use] pub fn error_text(body: &[u8]) -> Option<String> => "The `error` string of a JSON error body." {
        serde_json::from_slice::<Value>(body).ok()?.get("error")?.as_str().map(str::to_owned)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::testing::{APPS_DOMAIN, AZURE_WORKSPACE_DOMAIN, WORKSPACE_DOMAIN, response};
    use crate::testing::{asserts, chk, eqs, for_cases};

    #[test]
    fn host_classification_and_mode_resolution() {
        use {AuthenticationMode as M, ServerAuthentication as A};
        let (ws_up, app_up) = (
            WORKSPACE_DOMAIN.to_ascii_uppercase(),
            APPS_DOMAIN.to_ascii_uppercase(),
        );
        for_cases! { o in { "https://databricks.com".into(); fmt! { "https://DBC-123.CLOUD.{ws_up}" }; fmt! { "https://adb-123.{AZURE_WORKSPACE_DOMAIN}:8443/omnigent?o=123" }; } {
            assert_eq!(A::for_origin(Some(&o)), A::DatabricksWorkspace, "{o}");
        }}
        for_cases! { o in { "https://databricksapps.com".into(); fmt! { "https://MY-APP.AZURE.{app_up}" }; } {
            assert_eq!(A::for_origin(Some(&o)), A::DatabricksApp, "{o}");
        }}
        for o in "https://example.com https://notdatabricks.com https://databricks.com.example.org https://databricksapps.com.example.org https://databricks.com@example.org".split(' ').chain(["not a URL"]) {
            assert_eq!(A::for_origin(Some(o)), A::Oidc, "{o}");
        }
        let hosted = ServerEndpoint::new("https://h.example.com/api").unwrap();
        let local = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
        let org =
            ServerEndpoint::new(&fmt! { "https://acme.cloud.{WORKSPACE_DOMAIN}/api?o=1" }).unwrap();
        let info = |s: &str| ServerInfo::from_json(s.as_bytes()).unwrap();
        let (ac, oi, sg) = (
            info(r#"{"single_user":false,"accounts_enabled":true,"login_url":"/login"}"#),
            info(r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/login"}"#),
            info(r#"{"single_user":true,"accounts_enabled":false}"#),
        );
        let auth = |mode| build! { ManifestAuth { mode, session_cookie: None, native_redirect_uris: vec![] } };
        for_cases! { (ep, i, want) in { (&hosted, &ac, M::Accounts); (&hosted, &oi, M::Oidc); (&org, &oi, M::Proxy); (&local, &sg, M::LocalSingleUser); (&hosted, &sg, M::Proxy); } {
            assert_eq!(mode_from_info(ep, i), want);
        }}
        asserts! { A::DatabricksApp.uses_in_web_view_auth(); !A::DatabricksWorkspace.uses_in_web_view_auth(); !A::Oidc.uses_in_web_view_auth(); }
        eqs! {
            resolve_mode(&hosted, Some(&auth(AuthMode::Oidc)), &sg) => M::Oidc;
            resolve_mode(&local, Some(&auth(AuthMode::None)), &sg) => M::LocalSingleUser;
            resolve_mode(&hosted, Some(&auth(AuthMode::None)), &sg) => M::Proxy;
            resolve_mode(&hosted, Some(&auth(AuthMode::Unknown { value: "saml".into() })), &sg) => M::Unsupported { mode: "saml".into() };
        }
    }

    #[test]
    fn info_decoding_and_json_response_policy() {
        use HostedAuthError as E;
        chk! {
            ServerInfo::from_json(b"{}") => Err(E::MalformedResponse { .. });
            check_json_response(&response(200, "text/html", "<html>"), false) => Err(E::MalformedResponse { .. });
        }
        assert!(
            ServerInfo::from_json(
                br#"{"single_user":false,"accounts_enabled":false,"login_url":5}"#
            )
            .is_err()
        );
        for_cases! { (st, ct, body, accept_202, want) in {
            (200, "application/json; charset=utf-8", "{}", false, Ok(()));
            (202, "application/json", "{}", false, Err(E::HttpStatus { status: 202 }));
            (202, "application/json", "{}", true, Ok(()));
            (302, "text/html", "", false, Err(E::RedirectNotAllowed));
            (403, "application/json", "{}", false, Err(E::Forbidden));
            (401, "application/json", r#"{"error":"nope"}"#, false, Err(E::Unauthorized { reason: Some("nope".into()) }));
        } { assert_eq!(check_json_response(&response(st, ct, body), accept_202), want); }}
    }
}
