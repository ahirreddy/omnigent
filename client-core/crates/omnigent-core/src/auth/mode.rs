//! Which sign-in a server needs: host classification, `/v1/info` discovery, and the manifest.

use omnigent_protocol::{AuthMode, ManifestAuth};
use serde_json::Value;
use url::Url;

use super::endpoint::ServerEndpoint;
use super::errors::HostedAuthError;
use crate::http::{HttpRequest, HttpResponse};
use crate::macros::{pub_enums, pub_structs};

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
    /// Classifies a host name; `None` or empty is [`ServerAuthentication::Oidc`].
    #[must_use]
    pub fn for_host(host: Option<&str>) -> Self {
        let Some(host) = host
            .map(str::to_ascii_lowercase)
            .filter(|host| !host.is_empty())
        else {
            return Self::Oidc;
        };
        if WORKSPACE_DOMAINS
            .iter()
            .any(|domain| matches_domain(&host, domain))
        {
            Self::DatabricksWorkspace
        } else if matches_domain(&host, APPS_DOMAIN) {
            Self::DatabricksApp
        } else {
            Self::Oidc
        }
    }

    /// Classifies a URL by its host alone.
    #[must_use]
    pub fn for_url(url: &Url) -> Self {
        Self::for_host(url.host_str())
    }

    /// Classifies an origin or URL string; unparseable input is [`ServerAuthentication::Oidc`].
    #[must_use]
    pub fn for_origin(origin: Option<&str>) -> Self {
        origin
            .and_then(|origin| Url::parse(origin).ok())
            .map_or(Self::Oidc, |url| Self::for_url(&url))
    }

    /// Only Databricks Apps keep their sign-in inside the web view.
    #[must_use]
    pub const fn uses_in_web_view_auth(self) -> bool {
        matches!(self, Self::DatabricksApp)
    }
}

fn matches_domain(host: &str, domain: &str) -> bool {
    host == domain
        || host
            .strip_suffix(domain)
            .is_some_and(|prefix| prefix.ends_with('.'))
}

impl ServerInfo {
    /// Decodes a `/v1/info` body.
    /// # Errors
    /// [`HostedAuthError::MalformedResponse`] when the body is not such an object.
    pub fn from_json(body: &[u8]) -> Result<Self, HostedAuthError> {
        let value: Value = serde_json::from_slice(body).map_err(|error| malformed(&error))?;
        let object = value
            .as_object()
            .ok_or_else(|| malformed(&"/v1/info is not an object"))?;
        let flag = |name: &str| {
            object
                .get(name)
                .and_then(Value::as_bool)
                .ok_or_else(|| malformed(&format!("/v1/info.{name} is not a boolean")))
        };
        let login_url = match object.get("login_url") {
            None | Some(Value::Null) => None,
            Some(Value::String(url)) => Some(url.clone()),
            Some(_) => return Err(malformed(&"/v1/info.login_url is not a string")),
        };
        let needs_setup = match object.get("needs_setup") {
            None | Some(Value::Null) => false,
            Some(Value::Bool(value)) => *value,
            Some(_) => return Err(malformed(&"/v1/info.needs_setup is not a boolean")),
        };
        Ok(Self {
            single_user: flag("single_user")?,
            accounts_enabled: flag("accounts_enabled")?,
            login_url,
            needs_setup,
            sidebar_read: if object.get("sidebar_snapshot").and_then(Value::as_bool) == Some(true) {
                SidebarRead::Snapshot
            } else {
                SidebarRead::SeparatePages
            },
            session_event_types: Self::session_event_types(&value)
                .map(str::to_owned)
                .collect(),
        })
    }

    pub(crate) fn session_event_types(info: &Value) -> impl Iterator<Item = &str> {
        info.get("session_event_types")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
    }
}

fn malformed(detail: &impl ToString) -> HostedAuthError {
    HostedAuthError::MalformedResponse {
        detail: detail.to_string(),
    }
}

/// `GET /v1/info` for `endpoint`, unauthenticated.
/// # Errors
/// See [`ServerEndpoint::request`].
pub fn info_request(endpoint: &ServerEndpoint) -> Result<HttpRequest, HostedAuthError> {
    endpoint.request("/v1/info", &[], None)
}

/// `NativeLab`'s mode derivation from `/v1/info` alone, for servers without a manifest `auth` block.
#[must_use]
pub fn mode_from_info(endpoint: &ServerEndpoint, info: &ServerInfo) -> AuthenticationMode {
    if endpoint.databricks_org_id().is_some() {
        AuthenticationMode::Proxy
    } else if info.accounts_enabled {
        AuthenticationMode::Accounts
    } else if info.login_url.as_deref() == Some("/auth/login") {
        AuthenticationMode::Oidc
    } else if is_local_single_user(endpoint, info) {
        AuthenticationMode::LocalSingleUser
    } else {
        AuthenticationMode::Proxy
    }
}

/// Whether `info` describes the explicit single-user runtime on a loopback `http://` root: the server reports `single_user` and has no sign-in of its own (no accounts, no login URL).
#[must_use]
pub fn is_local_single_user(endpoint: &ServerEndpoint, info: &ServerInfo) -> bool {
    endpoint.is_loopback_http()
        && endpoint.databricks_org_id().is_none()
        && info.is_pure_single_user()
}

impl ServerInfo {
    /// `single_user` with no accounts and no login URL: nothing to sign in to.
    #[must_use]
    pub const fn is_pure_single_user(&self) -> bool {
        self.single_user && !self.accounts_enabled && self.login_url.is_none()
    }
}

/// The mode from the manifest's `auth` block when the server sent one, otherwise from `/v1/info`.
#[must_use]
pub fn resolve_mode(
    endpoint: &ServerEndpoint,
    manifest_auth: Option<&ManifestAuth>,
    info: &ServerInfo,
) -> AuthenticationMode {
    if endpoint.databricks_org_id().is_some() {
        return AuthenticationMode::Proxy;
    }
    let Some(auth) = manifest_auth else {
        return mode_from_info(endpoint, info);
    };
    match &auth.mode {
        AuthMode::Oidc => AuthenticationMode::Oidc,
        AuthMode::Accounts => AuthenticationMode::Accounts,
        AuthMode::None | AuthMode::Header if is_local_single_user(endpoint, info) => {
            AuthenticationMode::LocalSingleUser
        }
        AuthMode::Header | AuthMode::Custom | AuthMode::None => AuthenticationMode::Proxy,
        AuthMode::Unknown { value } => AuthenticationMode::Unsupported {
            mode: value.clone(),
        },
    }
}

/// Maps the `/v1/info` response into a discovery result.
/// # Errors
/// As [`info_from_response`].
pub fn discovery_from_info_response(
    endpoint: &ServerEndpoint,
    manifest_auth: Option<&ManifestAuth>,
    response: &HttpResponse,
) -> Result<AuthenticationDiscovery, HostedAuthError> {
    let info = info_from_response(response)?;
    Ok(discovery_from_info(endpoint, manifest_auth, &info))
}

/// The `/v1/info` response's auth fields.
/// # Errors
/// The status checks of [`check_json_response`], then [`ServerInfo::from_json`].
pub fn info_from_response(response: &HttpResponse) -> Result<ServerInfo, HostedAuthError> {
    check_json_response(response, false)?;
    ServerInfo::from_json(&response.body)
}

/// The discovery result `info` gives for `endpoint`.
#[must_use]
pub fn discovery_from_info(
    endpoint: &ServerEndpoint,
    manifest_auth: Option<&ManifestAuth>,
    info: &ServerInfo,
) -> AuthenticationDiscovery {
    AuthenticationDiscovery {
        mode: resolve_mode(endpoint, manifest_auth, info),
        base_url: endpoint.base_url().to_owned(),
        needs_setup: info.needs_setup,
    }
}

/// `NativeLab`'s response policy for auth endpoints: 200 (and 202 when `allow_pending`) with a JSON body; a 3xx is never followed; 401 and 403 are typed.
/// # Errors
/// [`HostedAuthError::RedirectNotAllowed`], [`HostedAuthError::Unauthorized`], [`HostedAuthError::Forbidden`], [`HostedAuthError::HttpStatus`], or [`HostedAuthError::MalformedResponse`] for a non-JSON body.
pub fn check_json_response(
    response: &HttpResponse,
    allow_pending: bool,
) -> Result<(), HostedAuthError> {
    match response.status {
        200 => {}
        202 if allow_pending => {}
        300..=399 => return Err(HostedAuthError::RedirectNotAllowed),
        401 => {
            return Err(HostedAuthError::Unauthorized {
                reason: error_text(&response.body),
            });
        }
        403 => return Err(HostedAuthError::Forbidden),
        status => return Err(HostedAuthError::HttpStatus { status }),
    }
    let content_type = response
        .header("Content-Type")
        .unwrap_or_default()
        .to_ascii_lowercase();
    let mime = content_type.split(';').next().unwrap_or_default().trim();
    if mime != "application/json" {
        return Err(malformed(&format!(
            "expected application/json, got {mime:?}"
        )));
    }
    Ok(())
}

/// The `error` string of a JSON error body, if any.
#[must_use]
pub fn error_text(body: &[u8]) -> Option<String> {
    serde_json::from_slice::<Value>(body)
        .ok()?
        .get("error")?
        .as_str()
        .map(str::to_owned)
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
        for_cases! { o in { "https://databricks.com".into(); format!("https://DBC-123.CLOUD.{ws_up}"); format!("https://adb-123.{AZURE_WORKSPACE_DOMAIN}:8443/omnigent?o=123"); } {
            assert_eq!(A::for_origin(Some(&o)), A::DatabricksWorkspace, "{o}");
        }}
        for_cases! { o in { "https://databricksapps.com".into(); format!("https://MY-APP.AZURE.{app_up}"); } {
            assert_eq!(A::for_origin(Some(&o)), A::DatabricksApp, "{o}");
        }}
        let oidc = "https://example.com https://notdatabricks.com https://databricks.com.example.org https://databricksapps.com.example.org https://databricks.com@example.org";
        for o in oidc.split(' ').chain(["not a URL"]) {
            assert_eq!(A::for_origin(Some(o)), A::Oidc, "{o}");
        }
        asserts! { A::DatabricksApp.uses_in_web_view_auth(); !A::DatabricksWorkspace.uses_in_web_view_auth(); !A::Oidc.uses_in_web_view_auth(); }
        let hosted = ServerEndpoint::new("https://h.example.com/api").unwrap();
        let local = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
        let org =
            ServerEndpoint::new(&format!("https://acme.cloud.{WORKSPACE_DOMAIN}/api?o=1")).unwrap();
        let info = |s: &str| ServerInfo::from_json(s.as_bytes()).unwrap();
        let ac = info(r#"{"single_user":false,"accounts_enabled":true,"login_url":"/login"}"#);
        let oi =
            info(r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/login"}"#);
        let sg = info(r#"{"single_user":true,"accounts_enabled":false}"#);
        let auth = |mode| ManifestAuth {
            mode,
            session_cookie: None,
            native_redirect_uris: vec![],
        };
        for_cases! { (ep, i, want) in { (&hosted, &ac, M::Accounts); (&hosted, &oi, M::Oidc); (&org, &oi, M::Proxy); (&local, &sg, M::LocalSingleUser); (&hosted, &sg, M::Proxy); } {
            assert_eq!(mode_from_info(ep, i), want);
        }}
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
