//! The direct API root a native client talks to, and the requests it builds.

use url::Url;

use super::SecretString;
use super::errors::HostedAuthError;
use crate::http::{HttpHeader, HttpRequest};
use crate::macros::{build, choose, methods, pub_consts, pub_structs};

pub_consts! {
    const LOCAL_HOSTS: [&str; 2] = ["127.0.0.1", "[::1]"];
    const DATABRICKS_SUFFIXES: [&str; 2] = [".databricks.com", ".azuredatabricks.net"];
    pub const DATABRICKS_ORG_HEADER: &str = "X-Databricks-Org-Id" => "The org header Databricks routes workspace requests by.";
    pub const ADMIN_VIEW_OFF_COOKIE: &str = "omnigent_admin_view=off" => "The cookie an admin sends to use their normal session access.";
}

pub_structs! {
    /// A validated, canonical API root.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct ServerEndpoint { base_url: String, origin: String, mount: String, loopback_http: bool, databricks_org_id: Option<String>, admin_view_off: bool }
    /// A server account: what per-account state (drafts, notifications, credentials) is keyed by.
    #[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)] pub struct ServerIdentityScope { pub server_url: String => "The canonical API root.", pub user_id: String => "The confirmed user id." }
}

impl ServerEndpoint {
    methods! {
        pub fn new(raw: &str) -> Result<Self, HostedAuthError> => "Validates and canonicalizes `raw`: lower-case scheme and host, no default port, no trailing slash.\n# Errors\n[`HostedAuthError::InvalidBaseUrl`] for anything outside the accepted shapes." {
            let invalid = || HostedAuthError::InvalidBaseUrl;
            if raw.contains('\\') || raw.chars().any(char::is_whitespace) { return Err(invalid()); }
            validate_raw_path(raw_path(raw)).map_err(|()| invalid())?;
            let url = Url::parse(raw).map_err(|_| invalid())?;
            let scheme = url.scheme();
            let host = url.host_str().filter(|h| !h.is_empty()).ok_or_else(invalid)?;
            if !url.username().is_empty() || url.password().is_some() || url.fragment().is_some() || url.port() == Some(0) { return Err(invalid()); }
            let local = scheme == "http" && LOCAL_HOSTS.contains(&host);
            if scheme != "https" && !local { return Err(invalid()); }
            let databricks_org_id = match url.query() {
                None => None,
                Some(q) => {
                    if scheme != "https" || !is_databricks_workspace_host(host) { return Err(invalid()); }
                    Some(org_selector(q).ok_or_else(invalid)?)
                }
            };
            let mount = url.path().trim_end_matches('/').to_owned();
            if local && !mount.is_empty() { return Err(invalid()); }
            let origin = url.origin().ascii_serialization();
            let mut base_url = format!("{origin}{mount}");
            if let Some(org) = &databricks_org_id { base_url.push_str("?o="); base_url.push_str(org); }
            Ok(build! { Self { base_url, origin, mount, loopback_http: local, databricks_org_id, admin_view_off: false } })
        }
        #[must_use] pub const fn with_admin_view(mut self, enabled: bool) -> Self => "This root with the admin view on or off." { self.admin_view_off = !enabled; self }
        #[must_use] pub const fn admin_view_off(&self) -> bool => "Whether requests carry the admin view's off cookie." { self.admin_view_off }
        #[must_use] pub fn cookie_header(&self) -> Option<HttpHeader> => "The `Cookie` header requests to this root carry, if any." { self.admin_view_off.then(|| HttpHeader::new("Cookie", ADMIN_VIEW_OFF_COOKIE)) }
        #[must_use] pub fn base_url(&self) -> &str => "The canonical API root, `?o=` selector included." { &self.base_url }
        #[must_use] pub fn origin(&self) -> &str => "`scheme://host[:port]`." { &self.origin }
        #[must_use] pub fn mount(&self) -> &str => "The mount path without a trailing slash; empty at the origin root." { &self.mount }
        #[must_use] pub const fn is_loopback_http(&self) -> bool => "A literal `http://` loopback root (`127.0.0.1` or `[::1]`, no mount)." { self.loopback_http }
        #[must_use] pub fn routes_by_host(&self) -> bool => "Whether this is a Databricks workspace, whose replicas are sharded by host." {
            self.origin.strip_prefix("https://").is_some_and(|h| is_databricks_workspace_host(h.split(':').next().unwrap_or(h)))
        }
        #[must_use] pub fn databricks_org_id(&self) -> Option<&str> => "The Databricks workspace selected by `?o=`." { self.databricks_org_id.as_deref() }
        pub fn url(&self, path: &str, query: &[(&str, &str)]) -> Result<String, HostedAuthError> => "The absolute URL of `path` under the mount, with `query` and no `o=` selector.\n# Errors\n[`HostedAuthError::InvalidBaseUrl`]." {
            if !path.starts_with('/') || ['?', '#', '%', '\\'].iter().any(|c| path.contains(*c)) || validate_raw_path(path).is_err() || (self.databricks_org_id.is_some() && query.iter().any(|(n, _)| *n == "o")) {
                return Err(HostedAuthError::InvalidBaseUrl);
            }
            let mut url = Url::parse(&format!("{}{}{path}", self.origin, self.mount)).map_err(|_| HostedAuthError::InvalidBaseUrl)?;
            if !query.is_empty() { url.query_pairs_mut().extend_pairs(query); }
            Ok(url.into())
        }
        pub fn websocket_url(&self, path: &str, query: &[(&str, &str)]) -> Result<String, HostedAuthError> => "The WebSocket URL of `path`.\n# Errors\nSee [`ServerEndpoint::url`]." {
            let http = self.url(path, query)?;
            http.strip_prefix("https://").map(|r| format!("wss://{r}"))
                .or_else(|| http.strip_prefix("http://").map(|r| format!("ws://{r}")))
                .ok_or(HostedAuthError::InvalidBaseUrl)
        }
        pub fn request(&self, path: &str, query: &[(&str, &str)], bearer: Option<&SecretString>) -> Result<HttpRequest, HostedAuthError> => "A `GET` of `path` accepting JSON.\n# Errors\nSee [`ServerEndpoint::request_with`]." {
            self.request_with("GET", path, query, "application/json", bearer)
        }
        pub fn request_with(&self, method: &str, path: &str, query: &[(&str, &str)], accept: &str, bearer: Option<&SecretString>) -> Result<HttpRequest, HostedAuthError> => "A request for `path` with explicit method and `Accept`.\n# Errors\n[`HostedAuthError::InvalidBaseUrl`] and [`HostedAuthError::Unauthorized`]." {
            let url = self.url(path, query)?;
            let mut headers = vec![HttpHeader::new("Accept", accept)];
            if let Some(org) = &self.databricks_org_id { headers.push(HttpHeader::new(DATABRICKS_ORG_HEADER, org.clone())); }
            headers.extend(self.cookie_header());
            if let Some(bearer) = bearer {
                validate_bearer(bearer.expose())?;
                headers.push(HttpHeader::new("Authorization", format!("Bearer {}", bearer.expose())));
            }
            Ok(build! { HttpRequest { method: method.to_owned(), url, headers, body: None } })
        }
        #[must_use] pub fn identity_scope(&self, user_id: &str) -> ServerIdentityScope => "The identity scope for `user_id` on this endpoint." {
            ServerIdentityScope { server_url: self.base_url.clone(), user_id: user_id.to_owned() }
        }
    }
}

impl ServerIdentityScope {
    methods! { #[must_use] pub fn account_id(&self) -> String => "`server_url + \"\\n\" + user_id`." { format!("{}\n{}", self.server_url, self.user_id) } }
}

methods! {
    pub fn validate_bearer(token: &str) -> Result<(), HostedAuthError> => "A bearer token: non-empty RFC 6750 `b64token`.\n# Errors\n[`HostedAuthError::Unauthorized`] for anything else." {
        let valid = !token.is_empty() && token.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~' | b'+' | b'/' | b'='));
        choose! { valid => Ok(()); Err(HostedAuthError::Unauthorized { reason: None }) }
    }
    fn raw_path(raw: &str) -> &str {
        let after = raw.split_once("://").map_or(raw, |(_, r)| r);
        let (before, _) = after.split_at(after.find(['?', '#']).unwrap_or(after.len()));
        before.find('/').map_or("", |s| before.split_at(s).1)
    }
    fn validate_raw_path(path: &str) -> Result<(), ()> {
        choose! { path.contains('%') || path.contains("//") || path.split('/').any(|s| s == "." || s == "..") => Err(()); Ok(()) }
    }
    fn org_selector(query: &str) -> Option<String> {
        let digits = query.strip_prefix("o=")?;
        (!digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit())).then(|| digits.to_owned())
    }
    #[must_use] pub fn is_databricks_workspace_host(host: &str) -> bool => "A documented Databricks workspace host." {
        let host = host.to_ascii_lowercase();
        DATABRICKS_SUFFIXES.iter().any(|s| host.ends_with(s))
            && host.split('.').all(|l| !l.is_empty() && !l.starts_with('-') && !l.ends_with('-') && l.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-'))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::testing::{APPS_DOMAIN, AZURE_WORKSPACE_DOMAIN, WORKSPACE_DOMAIN, header};
    const MOUNT: &str = "/api/2.0/omnigent";
    methods! {
        #[test] fn url_canonicalization_org_selectors_and_rejections() {
            use HostedAuthError as E;
            assert!(ServerEndpoint::new("http://127.0.0.1:6767/").unwrap().is_loopback_http() && ServerEndpoint::new("http://[::1]:6767").unwrap().is_loopback_http());
            assert_eq!(ServerEndpoint::new("https://EXAMPLE.invalid:443/api/2.0/").unwrap().base_url(), "https://example.invalid/api/2.0");
            for bad in "http://localhost:6767 http://192.168.1.2:6767 http://127.0.0.1:6767/api http://127.0.0.1:6767?token=secret https://user:pass@example.invalid/api https://example.invalid/api/../other https://example.invalid/api/%2Fother https://example.invalid/#fragment".split(' ') {
                assert_eq!(ServerEndpoint::new(bad), Err(E::InvalidBaseUrl), "{bad}");
            }
            let ep = ServerEndpoint::new("https://h.example.com/api").unwrap();
            for p in "v1/me /v1//me /v1/../me /v1/me?x=1 /v1/%2e".split(' ') { assert_eq!(ep.url(p, &[]), Err(E::InvalidBaseUrl), "{p}"); }
            for tok in ["", "a\r\nX-Forwarded-Email: bob", " bearer value "] { assert_eq!(ep.request("/v1/me", &[], Some(&SecretString::new(tok))), Err(E::Unauthorized { reason: None })); }
            for h in [format!("dbc-test.cloud.{WORKSPACE_DOMAIN}"), format!("adb-123.4.{AZURE_WORKSPACE_DOMAIN}")] {
                let e = ServerEndpoint::new(&format!("https://{}:443{MOUNT}/?o=123", h.to_ascii_uppercase())).unwrap();
                assert_eq!((e.base_url(), e.databricks_org_id()), (format!("https://{h}{MOUNT}?o=123").as_str(), Some("123")));
            }
            for q in ["", "o=", "o=-1", "O=123", "o=123&o=123", "o=123&other=1", "o=%31"] {
                assert_eq!(ServerEndpoint::new(&format!("https://acme.{WORKSPACE_DOMAIN}{MOUNT}?{q}")), Err(E::InvalidBaseUrl), "{q}");
            }
            for root in [format!("http://acme.{WORKSPACE_DOMAIN}"), "https://example.invalid".into(), "https://evildatabricks.com".into(), "https://acme.databricks.com.evil.invalid".into(), format!("https://app.aws.{APPS_DOMAIN}")] {
                assert_eq!(ServerEndpoint::new(&format!("{root}?o=123")), Err(E::InvalidBaseUrl), "{root}");
            }
        }
        #[test] fn requests_websockets_cookies_and_identity_scope() {
            let host = format!("fixture.cloud.{WORKSPACE_DOMAIN}");
            let ep = ServerEndpoint::new(&format!("https://{host}:8443{MOUNT}?o=123")).unwrap();
            let (tok, q) = (SecretString::new("fixture-token"), [("after", "cursor/+?&"), ("limit", "20")]);
            let req = ep.request("/v1/sessions", &q, Some(&tok)).unwrap();
            assert_eq!((header(&req, "Authorization"), header(&req, DATABRICKS_ORG_HEADER), header(&req, "Cookie")), (Some("Bearer fixture-token"), Some("123"), None));
            assert_eq!(ep.request("/v1/sessions", &[("o", "456")], Some(&tok)), Err(HostedAuthError::InvalidBaseUrl));
            assert!(ep.websocket_url("/v1/sessions/updates", &q).unwrap().starts_with(&format!("wss://{host}:8443{MOUNT}/v1/sessions/updates?")));
            let local = ServerEndpoint::new("http://127.0.0.1:6767").unwrap();
            assert_eq!(local.websocket_url("/v1/sessions/updates", &[]).unwrap(), "ws://127.0.0.1:6767/v1/sessions/updates");
            let off = local.with_admin_view(false);
            assert!(off.admin_view_off() && off.clone().with_admin_view(true).cookie_header().is_none());
            assert_eq!(header(&off.request("/v1/info", &[], None).unwrap(), "Cookie"), Some(ADMIN_VIEW_OFF_COOKIE));
            let other = ServerEndpoint::new(&format!("https://{host}:8443{MOUNT}?o=456")).unwrap();
            assert_ne!(ep.identity_scope("alice"), other.identity_scope("alice"));
            assert_ne!(ep.identity_scope("alice"), ep.identity_scope("bob"));
        }
    }
}
