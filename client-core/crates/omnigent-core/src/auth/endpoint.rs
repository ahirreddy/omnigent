//! The direct API root a native client talks to, and the requests it builds.
//!
//! Port of `NativeLab`'s `ServerEndpoint` (`ServerConnection.swift`). This is the API root including
//! any deployment mount (`https://host/api/2.0/omnigent`), not a web UI URL. Accepted roots are:
//!
//! - `https://` URLs with an optional mount path;
//! - literal loopback `http://127.0.0.1[:port]` or `http://[::1][:port]` roots. These only
//!   relax the TLS requirement for a server on this machine; they say nothing about how it signs
//!   in. A loopback server may run accounts, OIDC or single-user mode, and the server's own
//!   answer (`/v1/info` and the manifest, see [`super::mode::resolve_mode`]) decides which;
//! - on a Databricks workspace host only, exactly one numeric `?o=<workspace-id>` selector, which
//!   becomes the `X-Databricks-Org-Id` header and never a request query parameter.
//!
//! Userinfo, fragments, other queries, encoded or dot path segments, empty segments and
//! backslashes are rejected at construction, before any request.

use url::Url;

use super::SecretString;
use super::errors::HostedAuthError;
use crate::http::{HttpHeader, HttpRequest};

const LOCAL_HOSTS: [&str; 2] = ["127.0.0.1", "[::1]"];
const DATABRICKS_SUFFIXES: [&str; 2] = [".databricks.com", ".azuredatabricks.net"];

/// The org header Databricks routes workspace requests by.
pub const DATABRICKS_ORG_HEADER: &str = "X-Databricks-Org-Id";

/// The cookie an admin sends to use their normal session access (`AdminViewMiddleware`); the
/// server reads it on every request, the session stream and update socket included.
pub const ADMIN_VIEW_OFF_COOKIE: &str = "omnigent_admin_view=off";

/// A validated, canonical API root.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ServerEndpoint {
    base_url: String,
    origin: String,
    mount: String,
    loopback_http: bool,
    databricks_org_id: Option<String>,
    admin_view_off: bool,
}

impl ServerEndpoint {
    /// Validates and canonicalizes `raw`: lower-case scheme and host, no default port, no trailing
    /// slash.
    ///
    /// # Errors
    ///
    /// [`HostedAuthError::InvalidBaseUrl`] for anything outside the accepted shapes.
    pub fn new(raw: &str) -> Result<Self, HostedAuthError> {
        let invalid = || HostedAuthError::InvalidBaseUrl;
        if raw.contains('\\') || raw.chars().any(char::is_whitespace) {
            return Err(invalid());
        }
        validate_raw_path(raw_path(raw)).map_err(|()| invalid())?;
        let url = Url::parse(raw).map_err(|_| invalid())?;
        let scheme = url.scheme();
        let host = url
            .host_str()
            .filter(|host| !host.is_empty())
            .ok_or_else(invalid)?;
        if !url.username().is_empty()
            || url.password().is_some()
            || url.fragment().is_some()
            || url.port() == Some(0)
        {
            return Err(invalid());
        }
        let local = scheme == "http" && LOCAL_HOSTS.contains(&host);
        if scheme != "https" && !local {
            return Err(invalid());
        }
        let databricks_org_id = match url.query() {
            None => None,
            Some(query) => {
                if scheme != "https" || !is_databricks_workspace_host(host) {
                    return Err(invalid());
                }
                Some(org_selector(query).ok_or_else(invalid)?)
            }
        };
        let mount = url.path().trim_end_matches('/').to_owned();
        if local && !mount.is_empty() {
            return Err(invalid());
        }
        let origin = url.origin().ascii_serialization();
        let mut base_url = format!("{origin}{mount}");
        if let Some(org) = &databricks_org_id {
            base_url.push_str("?o=");
            base_url.push_str(org);
        }
        Ok(Self {
            base_url,
            origin,
            mount,
            loopback_http: local,
            databricks_org_id,
            admin_view_off: false,
        })
    }

    /// This root with the admin view on (the server's default) or off. Off, every request
    /// carries [`ADMIN_VIEW_OFF_COOKIE`], so an admin gets only their own session access.
    #[must_use]
    pub const fn with_admin_view(mut self, enabled: bool) -> Self {
        self.admin_view_off = !enabled;
        self
    }

    /// Whether requests carry the admin view's off cookie.
    #[must_use]
    pub const fn admin_view_off(&self) -> bool {
        self.admin_view_off
    }

    /// The `Cookie` header requests to this root carry, if any.
    #[must_use]
    pub fn cookie_header(&self) -> Option<HttpHeader> {
        self.admin_view_off
            .then(|| HttpHeader::new("Cookie", ADMIN_VIEW_OFF_COOKIE))
    }

    /// The canonical API root, `?o=` selector included.
    #[must_use]
    pub fn base_url(&self) -> &str {
        &self.base_url
    }

    /// `scheme://host[:port]`.
    #[must_use]
    pub fn origin(&self) -> &str {
        &self.origin
    }

    /// The mount path without a trailing slash; empty at the origin root.
    #[must_use]
    pub fn mount(&self) -> &str {
        &self.mount
    }

    /// A literal `http://` loopback root (`127.0.0.1` or `[::1]`, no mount).
    ///
    /// This is only about transport: it is the one shape allowed without TLS. It does not mean
    /// single-user. Whether the server needs credentials comes from its auth mode
    /// ([`super::mode::resolve_mode`]), and a connection records what it confirmed
    /// ([`super::hosted::HostedConnection::is_single_user`]).
    #[must_use]
    pub const fn is_loopback_http(&self) -> bool {
        self.loopback_http
    }

    /// Whether this is a Databricks workspace, whose replicas are sharded by host: requests for a
    /// session or host carry the routing key (see `client::SLICE_KEY_HEADER`).
    #[must_use]
    pub fn routes_by_host(&self) -> bool {
        self.origin.strip_prefix("https://").is_some_and(|host| {
            is_databricks_workspace_host(host.split(':').next().unwrap_or(host))
        })
    }

    /// The Databricks workspace selected by `?o=`. Never inferred from the hostname.
    #[must_use]
    pub fn databricks_org_id(&self) -> Option<&str> {
        self.databricks_org_id.as_deref()
    }

    /// The absolute URL of `path` under the mount, with `query` and no `o=` selector.
    ///
    /// # Errors
    ///
    /// [`HostedAuthError::InvalidBaseUrl`] for a path that is not a plain absolute route, or a
    /// query that would override the saved workspace selector.
    pub fn url(&self, path: &str, query: &[(&str, &str)]) -> Result<String, HostedAuthError> {
        if !path.starts_with('/')
            || ['?', '#', '%', '\\'].iter().any(|c| path.contains(*c))
            || validate_raw_path(path).is_err()
            || (self.databricks_org_id.is_some() && query.iter().any(|(name, _)| *name == "o"))
        {
            return Err(HostedAuthError::InvalidBaseUrl);
        }
        let mut url = Url::parse(&format!("{}{}{path}", self.origin, self.mount))
            .map_err(|_| HostedAuthError::InvalidBaseUrl)?;
        if !query.is_empty() {
            url.query_pairs_mut().extend_pairs(query);
        }
        Ok(url.into())
    }

    /// The WebSocket URL of `path`: `ws://` for a loopback `http://` root, `wss://` otherwise.
    ///
    /// # Errors
    ///
    /// See [`ServerEndpoint::url`].
    pub fn websocket_url(
        &self,
        path: &str,
        query: &[(&str, &str)],
    ) -> Result<String, HostedAuthError> {
        let http = self.url(path, query)?;
        let rest = http
            .strip_prefix("https://")
            .map(|rest| format!("wss://{rest}"))
            .or_else(|| {
                http.strip_prefix("http://")
                    .map(|rest| format!("ws://{rest}"))
            });
        rest.ok_or(HostedAuthError::InvalidBaseUrl)
    }

    /// A `GET` of `path` accepting JSON, carrying the org header and, when given, the bearer.
    ///
    /// # Errors
    ///
    /// See [`ServerEndpoint::request_with`].
    pub fn request(
        &self,
        path: &str,
        query: &[(&str, &str)],
        bearer: Option<&SecretString>,
    ) -> Result<HttpRequest, HostedAuthError> {
        self.request_with("GET", path, query, "application/json", bearer)
    }

    /// A request for `path` with explicit method and `Accept`.
    ///
    /// # Errors
    ///
    /// [`HostedAuthError::InvalidBaseUrl`] (see [`ServerEndpoint::url`]) and
    /// [`HostedAuthError::Unauthorized`] for a bearer [`validate_bearer`] rejects.
    pub fn request_with(
        &self,
        method: &str,
        path: &str,
        query: &[(&str, &str)],
        accept: &str,
        bearer: Option<&SecretString>,
    ) -> Result<HttpRequest, HostedAuthError> {
        let url = self.url(path, query)?;
        let mut headers = vec![HttpHeader::new("Accept", accept)];
        if let Some(org) = &self.databricks_org_id {
            headers.push(HttpHeader::new(DATABRICKS_ORG_HEADER, org.clone()));
        }
        headers.extend(self.cookie_header());
        if let Some(bearer) = bearer {
            validate_bearer(bearer.expose())?;
            headers.push(HttpHeader::new(
                "Authorization",
                format!("Bearer {}", bearer.expose()),
            ));
        }
        Ok(HttpRequest {
            method: method.to_owned(),
            url,
            headers,
            body: None,
        })
    }

    /// The identity scope for `user_id` on this endpoint.
    #[must_use]
    pub fn identity_scope(&self, user_id: &str) -> ServerIdentityScope {
        ServerIdentityScope {
            server_url: self.base_url.clone(),
            user_id: user_id.to_owned(),
        }
    }
}

/// A server account: what per-account state (drafts, notifications, credentials) is keyed by.
/// Two Databricks workspaces on one host are different scopes.
#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct ServerIdentityScope {
    /// The canonical API root.
    pub server_url: String,
    /// The confirmed user id.
    pub user_id: String,
}

impl ServerIdentityScope {
    /// `server_url + "\n" + user_id`: the saved-account id and Keychain account name.
    #[must_use]
    pub fn account_id(&self) -> String {
        format!("{}\n{}", self.server_url, self.user_id)
    }
}

/// A bearer token: non-empty, only `A-Z a-z 0-9 - . _ ~ + / =` (RFC 6750 `b64token`).
///
/// # Errors
///
/// [`HostedAuthError::Unauthorized`] for anything else, so a CR/LF can never inject a header.
pub fn validate_bearer(token: &str) -> Result<(), HostedAuthError> {
    let valid = !token.is_empty()
        && token.bytes().all(|byte| {
            byte.is_ascii_alphanumeric()
                || matches!(byte, b'-' | b'.' | b'_' | b'~' | b'+' | b'/' | b'=')
        });
    if valid {
        Ok(())
    } else {
        Err(HostedAuthError::Unauthorized { reason: None })
    }
}

/// The part of `raw` between the authority and the query or fragment, as typed.
fn raw_path(raw: &str) -> &str {
    let after_scheme = raw.split_once("://").map_or(raw, |(_, rest)| rest);
    let end = after_scheme.find(['?', '#']).unwrap_or(after_scheme.len());
    let (before, _) = after_scheme.split_at(end);
    before
        .find('/')
        .map_or("", |start| before.split_at(start).1)
}

/// No percent escapes, empty segments, or dot segments: the `url` crate would decode or resolve
/// them silently, so they are checked before parsing.
fn validate_raw_path(path: &str) -> Result<(), ()> {
    if path.contains('%') || path.contains("//") {
        return Err(());
    }
    if path
        .split('/')
        .any(|segment| segment == "." || segment == "..")
    {
        return Err(());
    }
    Ok(())
}

fn org_selector(query: &str) -> Option<String> {
    let digits = query.strip_prefix("o=")?;
    (!digits.is_empty() && digits.bytes().all(|byte| byte.is_ascii_digit()))
        .then(|| digits.to_owned())
}

/// A documented Databricks workspace host: a subdomain of `databricks.com` or
/// `azuredatabricks.net` whose labels are LDH and do not start or end with `-`.
#[must_use]
pub fn is_databricks_workspace_host(host: &str) -> bool {
    let host = host.to_ascii_lowercase();
    DATABRICKS_SUFFIXES
        .iter()
        .any(|suffix| host.ends_with(suffix))
        && host.split('.').all(|label| {
            !label.is_empty()
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
        })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::testing::{APPS_DOMAIN, AZURE_WORKSPACE_DOMAIN, WORKSPACE_DOMAIN, header};

    const MOUNT: &str = "/api/2.0/omnigent";

    #[test]
    fn loopback_and_https_url_canonicalization_and_rejection() {
        for addr in ["http://127.0.0.1:6767/", "http://[::1]:6767"] {
            assert!(
                ServerEndpoint::new(addr).unwrap().is_loopback_http(),
                "{addr}"
            );
        }
        assert_eq!(
            ServerEndpoint::new("https://EXAMPLE.invalid:443/api/2.0/")
                .unwrap()
                .base_url(),
            "https://example.invalid/api/2.0"
        );

        for bad in [
            "http://localhost:6767",
            "http://192.168.1.2:6767",
            "http://127.0.0.1:6767/api",
            "http://127.0.0.1:6767?token=secret",
            "https://user:pass@example.invalid/api",
            "https://example.invalid/api/../other",
            "https://example.invalid/api/%2Fother",
            "https://example.invalid/#fragment",
        ] {
            assert_eq!(
                ServerEndpoint::new(bad),
                Err(HostedAuthError::InvalidBaseUrl),
                "{bad}"
            );
        }

        let endpoint = ServerEndpoint::new("https://h.example.com/api").unwrap();
        for bad_path in ["v1/me", "/v1//me", "/v1/../me", "/v1/me?x=1", "/v1/%2e"] {
            assert_eq!(
                endpoint.url(bad_path, &[]),
                Err(HostedAuthError::InvalidBaseUrl),
                "{bad_path}"
            );
        }
        for bad_token in ["", "a\r\nX-Forwarded-Email: bob", " bearer value "] {
            assert_eq!(
                endpoint.request("/v1/me", &[], Some(&SecretString::new(bad_token))),
                Err(HostedAuthError::Unauthorized { reason: None })
            );
        }
    }

    #[test]
    fn databricks_org_selectors_canonicalize_and_reject_spoofed_hosts() {
        for host in [
            format!("dbc-test.cloud.{WORKSPACE_DOMAIN}"),
            format!("adb-123.4.{AZURE_WORKSPACE_DOMAIN}"),
        ] {
            let ep = ServerEndpoint::new(&format!(
                "https://{}:443{MOUNT}/?o=123",
                host.to_ascii_uppercase()
            ))
            .unwrap();
            assert_eq!(ep.base_url(), format!("https://{host}{MOUNT}?o=123"));
            assert_eq!(ep.databricks_org_id(), Some("123"));
        }
        for bad_query in [
            "",
            "o=",
            "o=-1",
            "O=123",
            "o=123&o=123",
            "o=123&other=1",
            "o=%31",
        ] {
            assert_eq!(
                ServerEndpoint::new(&format!(
                    "https://acme.{WORKSPACE_DOMAIN}{MOUNT}?{bad_query}"
                )),
                Err(HostedAuthError::InvalidBaseUrl),
                "{bad_query}"
            );
        }
        for bad_root in [
            format!("http://acme.{WORKSPACE_DOMAIN}"),
            "https://example.invalid".to_owned(),
            "https://evildatabricks.com".to_owned(),
            "https://acme.databricks.com.evil.invalid".to_owned(),
            format!("https://app.aws.{APPS_DOMAIN}"),
        ] {
            assert_eq!(
                ServerEndpoint::new(&format!("{bad_root}?o=123")),
                Err(HostedAuthError::InvalidBaseUrl),
                "{bad_root}"
            );
        }
    }

    #[test]
    fn requests_websockets_org_header_admin_cookie_and_identity_scope() {
        let host = format!("fixture.cloud.{WORKSPACE_DOMAIN}");
        let ep = ServerEndpoint::new(&format!("https://{host}:8443{MOUNT}?o=123")).unwrap();
        let token = SecretString::new("fixture-token");
        let query = [("after", "cursor/+?&"), ("limit", "20")];
        let req = ep.request("/v1/sessions", &query, Some(&token)).unwrap();
        assert_eq!(header(&req, "Authorization"), Some("Bearer fixture-token"));
        assert_eq!(header(&req, DATABRICKS_ORG_HEADER), Some("123"));
        assert_eq!(header(&req, "Cookie"), None);
        assert_eq!(
            ep.request("/v1/sessions", &[("o", "456")], Some(&token)),
            Err(HostedAuthError::InvalidBaseUrl)
        );
        assert!(
            ep.websocket_url("/v1/sessions/updates", &query)
                .unwrap()
                .starts_with(&format!("wss://{host}:8443{MOUNT}/v1/sessions/updates?"))
        );

        let local = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
        assert_eq!(
            local.websocket_url("/v1/sessions/updates", &[]).unwrap(),
            "ws://127.0.0.1:6767/v1/sessions/updates"
        );
        let off = local.with_admin_view(false);
        assert!(off.admin_view_off());
        assert_eq!(
            header(&off.request("/v1/info", &[], None).unwrap(), "Cookie"),
            Some(ADMIN_VIEW_OFF_COOKIE)
        );
        assert!(off.with_admin_view(true).cookie_header().is_none());

        let other_org = ServerEndpoint::new(&format!("https://{host}:8443{MOUNT}?o=456")).unwrap();
        assert_ne!(
            ep.identity_scope("alice"),
            other_org.identity_scope("alice")
        );
        assert_ne!(ep.identity_scope("alice"), ep.identity_scope("bob"));
    }
}
