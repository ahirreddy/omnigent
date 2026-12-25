//! Web-context identity and workspace-session navigation policy.

use std::collections::BTreeSet;
use std::fmt;

use sha2::{Digest as _, Sha256};
use url::Url;

use super::config::OAuthConfiguration;
use super::error::DatabricksError;
use super::query;
use super::scope::CredentialScope;
use crate::auth::mode::ServerAuthentication;
use crate::macros::{build, choose, fmt, lut, methods, pub_consts, pub_structs};
use crate::server_url;

pub_consts! {
    pub const SESSION_COOKIE_NAME: &str = "DBAUTH" => "The name of the workspace session cookie.";
}

/// The 16-byte identifier of a context's isolated web-data store (RFC 9562 v8 UUID).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct StoreIdentifier([u8; 16]);

impl StoreIdentifier {
    methods! { #[must_use] pub const fn bytes(&self) -> [u8; 16] => "The raw bytes." { self.0 } }
}

impl fmt::Display for StoreIdentifier {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        for (i, byte) in self.0.iter().enumerate() {
            if matches!(i, 4 | 6 | 8 | 10) {
                f.write_str("-")?;
            }
            write!(f, "{byte:02X}")?;
        }
        Ok(())
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct WebContext => "A workspace page bound to its credential scope and web-data store." {
        configuration: OAuthConfiguration, scope: CredentialScope, page_url: Url,
    }
    #[derive(Clone, PartialEq, Eq)] pub struct SessionCookie => "A session cookie as the host's cookie store reports it." {
        pub name: String, pub value: String, pub domain: String, pub path: String,
        pub secure: bool, pub http_only: bool, pub expires_at_ms: Option<u64>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct WorkspaceSession => "A created workspace session." {
        pub page_url: Url, pub cookies: Vec<SessionCookie>, pub allowed_origins: BTreeSet<String>,
        pub configuration: OAuthConfiguration, pub workspace_id: Option<String>,
    }
}

impl fmt::Debug for SessionCookie {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SessionCookie")
            .field("name", &self.name)
            .field("value", &"<redacted>")
            .field("domain", &self.domain)
            .field("path", &self.path)
            .field("secure", &self.secure)
            .field("http_only", &self.http_only)
            .field("expires_at_ms", &self.expires_at_ms)
            .finish()
    }
}

impl WebContext {
    methods! {
        /// The context for a workspace `url`.
        /// # Errors
        /// [`DatabricksError::InvalidWorkspace`] for redirect/login paths or rejected URLs.
        pub fn new(url: &Url, configuration: &OAuthConfiguration) -> Result<Self, DatabricksError> {
            if configuration.is_redirect_page(url) || is_login_path(&decoded_path(url)) { return Err(DatabricksError::InvalidWorkspace); }
            Ok(build! { Self {
                configuration: configuration.clone(), scope: CredentialScope::new(url, configuration)?,
                page_url: server_url::workspace_ui_url_for_bare_root(url).unwrap_or_else(|| url.clone()),
            } })
        }
        /// The context for `url` when on a Databricks workspace domain; `Ok(None)` otherwise.
        /// # Errors
        /// Configuration error or [`WebContext::new`].
        pub fn resolve(url: &Url, configuration: impl FnOnce() -> Result<OAuthConfiguration, DatabricksError>) -> Result<Option<Self>, DatabricksError> {
            if ServerAuthentication::for_url(url) != ServerAuthentication::DatabricksWorkspace { return Ok(None); }
            Self::new(url, &configuration()?).map(Some)
        }
        /// The same scope and store, showing `url`.
        /// # Errors
        /// [`DatabricksError::WorkspaceChanged`] when `o=` differs, or [`WebContext::new`].
        pub fn navigating(&self, url: &Url) -> Result<Self, DatabricksError> {
            let target = Self::new(url, &self.configuration)?;
            if let (Some(cur), Some(next)) = (self.scope.workspace_id(), target.scope.workspace_id()) && cur != next {
                return Err(DatabricksError::WorkspaceChanged);
            }
            Ok(build! { Self { configuration: self.configuration.clone(), scope: self.scope.clone(), page_url: target.page_url } })
        }
        #[must_use] pub const fn configuration(&self) -> &OAuthConfiguration => "The client configuration." { &self.configuration }
        #[must_use] pub const fn scope(&self) -> &CredentialScope => "The credential scope." { &self.scope }
        #[must_use] pub const fn page_url(&self) -> &Url => "The page to load." { &self.page_url }
        #[must_use] pub fn store_identifier(&self) -> StoreIdentifier => "Isolated web-data store v8 UUID." {
            let digest = Sha256::digest(fmt! { "omnigent.databricks.web.v1:{}", self.scope.account() });
            let mut bytes = [0_u8; 16];
            for (slot, byte) in bytes.iter_mut().zip(digest.iter()) { *slot = *byte; }
            bytes[6] = (bytes[6] & 0x0F) | 0x80;
            bytes[8] = (bytes[8] & 0x3F) | 0x80;
            StoreIdentifier(bytes)
        }
    }
}

impl SessionCookie {
    methods! {
        fn bare_domain(&self) -> String {
            let d = self.domain.to_ascii_lowercase();
            d.strip_prefix('.').map_or_else(|| d.clone(), str::to_owned)
        }
        #[must_use] pub fn applies_to(&self, url: &Url, now_ms: u64) -> bool => "Whether the cookie would be sent to `url` at `now_ms`." {
            let Some(host) = url.host_str().map(str::to_ascii_lowercase) else { return false; };
            let domain = self.bare_domain();
            let matches_host = host == domain || (self.domain.starts_with('.') && host.ends_with(&fmt! { ".{domain}" }));
            let path = choose! { url.path().is_empty() => "/"; url.path() };
            let prefix = choose! { self.path.ends_with('/') => self.path.clone(); fmt! { "{}/", self.path } };
            matches_host && (path == self.path || path.starts_with(&prefix))
                && (!self.secure || url.scheme() == "https")
                && self.expires_at_ms.is_none_or(|e| e > now_ms)
        }
        #[must_use] pub fn same_slot(&self, other: &Self) -> bool => "Whether this is the same cookie slot as `other`." {
            self.name == other.name && self.domain == other.domain && self.path == other.path
        }
    }
}

impl WorkspaceSession {
    methods! {
        #[must_use] pub fn for_context(context: &WebContext, cookies: Vec<SessionCookie>) -> Self => "A session for `context` allowing only its origin." {
            build! { Self {
                page_url: context.page_url().clone(), cookies,
                allowed_origins: BTreeSet::from([context.scope().workspace_origin().to_owned()]),
                configuration: context.configuration().clone(),
                workspace_id: context.scope().workspace_id().map(str::to_owned),
            } }
        }
        fn page_scope(&self, url: &Url) -> Option<CredentialScope> {
            let scope = CredentialScope::new(url, &self.configuration).ok()?;
            let ok = self.allowed_origins.contains(scope.workspace_origin())
                && match (scope.workspace_id(), self.workspace_id.as_deref()) { (Some(p), Some(s)) => p == s, _ => true };
            ok.then_some(scope)
        }
        #[must_use] pub fn is_authentication_url(&self, url: &Url) -> bool => "Whether `url` is this session's login page." {
            self.page_scope(url).is_some() && is_login_path(&decoded_path(url))
        }
        #[must_use] pub fn is_sign_out_url(&self, url: &Url) -> bool => "Whether `url` is this session's logout navigation." {
            if self.page_scope(url).is_none() { return false; }
            let path = decoded_path(url);
            path == "/auth/logout" || path == "/logout" || (path == "/login.html" && url.query().and_then(query::items).is_some_and(|i| query::values(&i, "logout").contains(&Some("1"))))
        }
        #[must_use] pub fn navigation_url(&self, url: &Url) -> Option<Url> => "`url` normalized onto the bound workspace." {
            let scope = self.page_scope(url)?;
            if is_login_path(&decoded_path(url)) { return None; }
            let mut n = url.clone();
            n.set_host(Some(scope.host())).ok()?;
            n.set_port(None).ok()?;
            let same_origin = self.page_url.host_str().map(|h| fmt! { "https://{}", h.to_ascii_lowercase() }).as_deref() == Some(scope.workspace_origin());
            if same_origin && scope.workspace_id().is_none() && let Some(id) = &self.workspace_id { n.query_pairs_mut().append_pair("o", id); }
            Some(n)
        }
        #[must_use] pub fn has_installed_session_cookie(&self, installed: &[SessionCookie], now_ms: u64) -> bool => "Whether `installed` holds a live `Secure` `HttpOnly` session cookie issued by this session." {
            installed.iter().any(|c| {
                c.name == SESSION_COOKIE_NAME && c.secure && c.http_only && c.applies_to(&self.page_url, now_ms)
                    && self.cookies.iter().any(|i| i.same_slot(c) && i.value == c.value)
            })
        }
    }
}

methods! {
    fn decoded_path(url: &Url) -> String {
        let raw = url.path();
        let path = query::percent_decode(raw).unwrap_or_else(|| raw.to_owned());
        let trimmed = path.strip_suffix('/').filter(|t| !t.is_empty()).map(str::to_owned);
        trimmed.unwrap_or(path)
    }
    #[must_use] pub fn is_login_path(path: &str) -> bool => "Whether `path` is a Databricks login or OAuth path." {
        matches!(path, "/login" | "/login.html" | "/auth/login" | "/auth/callback" | "/auth/session/create") || path.starts_with("/login/") || path.starts_with("/oidc/")
    }
    fn fingerprint(url: &Url) -> String {
        const HEX: &[u8; 16] = b"0123456789abcdef";
        let mut hex = String::with_capacity(64);
        for byte in Sha256::digest(url.as_str()) {
            for nibble in [byte >> 4, byte & 0x0F] { if let Some(d) = HEX.get(usize::from(nibble)) { hex.push(char::from(*d)); } }
        }
        hex
    }
    #[must_use] pub fn context_identity(url: &Url, resolved: &Result<Option<WebContext>, DatabricksError>) -> String => "Which web-data strategy a URL uses." {
        lut! { resolved;
            Ok(Some(ctx)) => ctx.store_identifier().to_string();
            Ok(None) => "generic".to_owned();
            Err(_) => fmt! { "invalid-workspace:{}", fingerprint(url) };
        }
    }
    #[must_use] pub fn view_identity(url: &Url, resolved: &Result<Option<WebContext>, DatabricksError>) -> String => "View identity changing with page or web-data strategy." {
        let ctx = context_identity(url, resolved);
        choose! { ctx == "generic" => ctx; fmt! { "{ctx}:{}", fingerprint(url) } }
    }
    #[must_use] pub fn server_label(url: &Url, context: Option<&WebContext>) -> String => "`host[:port]` plus ` · <o>` when scoped." {
        let host = server_url::host_label(url);
        choose! { let Some(id) = context.and_then(|c| c.scope().workspace_id()) => fmt! { "{host} · {id}" }; host }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::databricks::test_support::{config, config_with, url};
    use crate::auth::testing::{APPS_DOMAIN, WORKSPACE_DOMAIN};
    use crate::testing::{asserts, eqs};
    fn host() -> String {
        format!("workspace.{WORKSPACE_DOMAIN}")
    }
    fn ws(path: &str) -> String {
        format!("https://{}{path}", host())
    }

    #[test]
    fn context_identity_navigation_and_cookies() {
        let wc = |raw: &str| WebContext::new(&url(raw), &config()).unwrap();
        let (first, same) = (
            wc(&ws("/omnigent?o=123")),
            wc(
                &fmt! { "https://{}:443/omnigent/c/abc?o=123&view=chat#msg", host().to_ascii_uppercase() },
            ),
        );
        let other_cli =
            WebContext::new(&url(&ws("/omnigent?o=123")), &config_with("other-client")).unwrap();
        let never = || -> Result<OAuthConfiguration, DatabricksError> {
            Err(DatabricksError::InvalidClientId)
        };
        let (root, sess) = (
            url(&ws("/omnigent")),
            WorkspaceSession::for_context(&first, Vec::new()),
        );
        for raw in [
            fmt! { "https://app.{APPS_DOMAIN}" },
            "https://example.com".into(),
        ] {
            assert_eq!(WebContext::resolve(&url(&raw), never), Ok(None));
        }
        for raw in [
            ws("/omnigent?o=456"),
            ws("/login"),
            fmt! { "http://{}/omnigent?o=123", host() },
        ] {
            assert_eq!(sess.navigation_url(&url(&raw)), None, "{raw}");
        }
        for p in ["/auth/logout", "/logout", "/login.html?logout=1"] {
            assert!(sess.is_sign_out_url(&url(&ws(p))), "{p}");
        }
        let ck = build! { SessionCookie { name: SESSION_COOKIE_NAME.into(), value: "secret-session".into(), domain: host(), path: "/omnigent".into(), secure: true, http_only: true, expires_at_ms: Some(2_000) } };
        let sub = build! { SessionCookie { domain: ".databricks.com".into(), ..ck.clone() } };
        let page = url(&ws("/omnigent/c/abc"));
        asserts! {
            first.store_identifier() != wc(&ws("/omnigent?o=456")).store_identifier();
            first.store_identifier() != other_cli.store_identifier();
            context_identity(&root, &WebContext::resolve(&root, never)).starts_with("invalid-workspace:");
            !sess.is_sign_out_url(&url(&ws("/auth/logout?o=456")));
            sess.is_authentication_url(&url(&ws("/login.html")));
            !sess.is_authentication_url(&url(&ws("/omnigent")));
            ck.applies_to(&page, 1_000); !ck.applies_to(&page, 2_000);
            !ck.applies_to(&url(&ws("/omnigents")), 0); !ck.applies_to(&url("data:text/plain,x"), 0);
            !ck.applies_to(&url(&fmt! { "http://{}/omnigent", host() }), 0);
            sub.applies_to(&page, 0); !format!("{ck:?}").contains("secret-session");
        }
        eqs! {
            (first.store_identifier(), first.store_identifier().to_string().as_str()) => (same.store_identifier(), "ED857FEF-C66B-808E-B645-B9F8DF423552");
            WebContext::new(&url(&ws("/oidc/v1/authorize")), &config()) => Err(DatabricksError::InvalidWorkspace);
            server_label(&url(&ws("/omnigent?o=123")), Some(&first)) => fmt! { "{} · 123", host() };
            sess.navigation_url(&url(&ws("/omnigent/c/abc"))).map(|u| u.to_string()) => Some(ws("/omnigent/c/abc?o=123"));
            first.navigating(&url(&ws("/omnigent?o=456"))) => Err(DatabricksError::WorkspaceChanged);
        }
    }
}
