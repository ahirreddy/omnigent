//! Build-time OAuth client configuration. Port of
//! `web/ios/Omnigent/DatabricksOAuthConfiguration.swift`.
//!
//! The client id and redirect URL are public build settings (the host reads them from its bundle);
//! there is never a client secret. The redirect is either an HTTPS callback the sign-in sheet
//! intercepts (iOS) or the RFC 8252 loopback `http://localhost`, which each attempt binds to the
//! port of a local listener before use (desktop; Databricks ignores the port when matching).

use url::Url;

use super::error::DatabricksError;

/// A validated public OAuth client: its id and its redirect (callback) URL.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct OAuthConfiguration {
    client_id: String,
    /// The redirect URL exactly as configured (or as bound to a loopback port); sent verbatim as
    /// `redirect_uri`.
    redirect_uri: String,
    redirect: Url,
    loopback: Loopback,
}

/// Whether the redirect is the loopback one, and the port it is bound to.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
enum Loopback {
    /// An HTTPS callback.
    No,
    /// `http://localhost`, not yet bound to a listener's port: not usable for an attempt.
    Unbound,
    /// `http://localhost:<port>`.
    Bound(u16),
}

/// The loopback redirect the published desktop client registers (RFC 8252 section 7.3).
pub const LOOPBACK_REDIRECT: &str = "http://localhost";

impl OAuthConfiguration {
    /// Validates the build settings.
    ///
    /// # Errors
    ///
    /// [`DatabricksError::InvalidClientId`] for an empty, blank, whitespace/control-containing,
    /// or unexpanded (`$(...)`) client id; [`DatabricksError::InvalidRedirectUrl`] unless the
    /// redirect is exactly [`LOOPBACK_REDIRECT`], or `https` with a host, a path, no userinfo, no
    /// port other than 443, no query and no fragment.
    pub fn new(client_id: &str, redirect_url: &str) -> Result<Self, DatabricksError> {
        if client_id.is_empty() || client_id.contains("$(") || has_space_or_control(client_id) {
            return Err(DatabricksError::InvalidClientId);
        }
        if redirect_url == LOOPBACK_REDIRECT {
            let redirect =
                Url::parse(redirect_url).map_err(|_| DatabricksError::InvalidRedirectUrl)?;
            return Ok(Self {
                client_id: client_id.to_owned(),
                redirect_uri: redirect_url.to_owned(),
                redirect,
                loopback: Loopback::Unbound,
            });
        }
        let redirect = parse_redirect(redirect_url).ok_or(DatabricksError::InvalidRedirectUrl)?;
        Ok(Self {
            client_id: client_id.to_owned(),
            redirect_uri: redirect_url.to_owned(),
            redirect,
            loopback: Loopback::No,
        })
    }

    /// Whether the redirect is the loopback one, which the host receives on a local listener in
    /// the system browser instead of intercepting an HTTPS callback.
    #[must_use]
    pub const fn is_loopback(&self) -> bool {
        !matches!(self.loopback, Loopback::No)
    }

    /// Whether an attempt can use this configuration: an HTTPS callback, or a loopback redirect
    /// bound to a port.
    #[must_use]
    pub const fn is_usable(&self) -> bool {
        !matches!(self.loopback, Loopback::Unbound)
    }

    /// This loopback client with its redirect bound to the local listener's `port`:
    /// `http://localhost:<port>`.
    ///
    /// # Errors
    ///
    /// [`DatabricksError::InvalidRedirectUrl`] for an HTTPS client or port 0.
    pub fn bound_to_port(&self, port: u16) -> Result<Self, DatabricksError> {
        if !self.is_loopback() || port == 0 {
            return Err(DatabricksError::InvalidRedirectUrl);
        }
        let redirect_uri = format!("{LOOPBACK_REDIRECT}:{port}");
        let redirect =
            Url::parse(&redirect_uri).map_err(|_| DatabricksError::InvalidRedirectUrl)?;
        Ok(Self {
            client_id: self.client_id.clone(),
            redirect_uri,
            redirect,
            loopback: Loopback::Bound(port),
        })
    }

    /// The public client id.
    #[must_use]
    pub fn client_id(&self) -> &str {
        &self.client_id
    }

    /// The redirect URL as configured, for `redirect_uri` parameters.
    #[must_use]
    pub fn redirect_uri(&self) -> &str {
        &self.redirect_uri
    }

    /// The parsed redirect URL.
    #[must_use]
    pub const fn redirect_url(&self) -> &Url {
        &self.redirect
    }

    /// The callback host the sign-in browser should intercept (`ASWebAuthenticationSession`'s
    /// `.https(host:path:)`).
    #[must_use]
    pub fn callback_host(&self) -> &str {
        self.redirect.host_str().unwrap_or_default()
    }

    /// The callback path the sign-in browser should intercept.
    #[must_use]
    pub fn callback_path(&self) -> &str {
        self.redirect.path()
    }

    /// Whether `url` is this client's callback: the redirect's scheme, same host
    /// (case-insensitive), same effective port, identical path, and no userinfo or fragment. The
    /// query is not compared; it carries the response. An unbound loopback client matches
    /// nothing.
    #[must_use]
    pub fn matches_callback(&self, url: &Url) -> bool {
        self.is_usable()
            && url.scheme() == self.redirect.scheme()
            && url
                .host_str()
                .zip(self.redirect.host_str())
                .is_some_and(|(actual, expected)| actual.eq_ignore_ascii_case(expected))
            && url.port_or_known_default() == self.redirect.port_or_known_default()
            && url.path() == self.redirect.path()
            && url.username().is_empty()
            && url.password().is_none()
            && url.fragment().is_none()
    }

    /// Whether `url` is the redirect page itself (same origin and path), which must never be
    /// treated as a workspace page.
    #[must_use]
    pub fn is_redirect_page(&self, url: &Url) -> bool {
        url.origin() == self.redirect.origin() && url.path() == self.redirect.path()
    }
}

fn has_space_or_control(value: &str) -> bool {
    value.chars().any(|c| c.is_whitespace() || c.is_control())
}

fn parse_redirect(raw: &str) -> Option<Url> {
    if raw.contains("$(") || has_space_or_control(raw) {
        return None;
    }
    // `Url` gives every https URL a path of at least "/", so require one in the input itself:
    // `https://example.com` has no path and is ambiguous as a callback.
    let (scheme, rest) = raw.split_once("://")?;
    if !scheme.eq_ignore_ascii_case("https") || !rest.contains('/') {
        return None;
    }
    let url = Url::parse(raw).ok()?;
    let valid = url.scheme() == "https"
        && url.host_str().is_some_and(|host| !host.is_empty())
        && url.username().is_empty()
        && url.password().is_none()
        && url.port().is_none_or(|port| port == 443)
        && url.query().is_none()
        && url.fragment().is_none();
    valid.then_some(url)
}

#[cfg(test)]
mod tests {
    use super::*;

    const REDIRECT: &str = "https://login.databricks.com/mobile-redirect";

    #[test]
    fn https_and_loopback_configs_validate_client_id_redirects_and_callbacks() {
        let cfg = OAuthConfiguration::new("custom-client", REDIRECT).unwrap();
        assert!(!cfg.is_loopback() && cfg.is_usable());
        assert_eq!(
            (cfg.client_id(), cfg.callback_host(), cfg.callback_path()),
            ("custom-client", "login.databricks.com", "/mobile-redirect")
        );
        assert!(cfg.matches_callback(
            &Url::parse("https://LOGIN.databricks.com:443/mobile-redirect?code=1").unwrap()
        ));
        assert!(
            !cfg.matches_callback(
                &Url::parse("https://other.example.com/mobile-redirect").unwrap()
            )
        );
        assert_eq!(
            cfg.bound_to_port(1234),
            Err(DatabricksError::InvalidRedirectUrl)
        );

        for bad_id in ["", " ", "client\nvalue", "$(DATABRICKS_OAUTH_CLIENT_ID)"] {
            assert_eq!(
                OAuthConfiguration::new(bad_id, REDIRECT),
                Err(DatabricksError::InvalidClientId)
            );
        }
        for bad_redirect in [
            "",
            "http://example.com/callback",
            "https://example.com",
            "https://example.com:8443/callback",
            "https://example.com/callback?next=foo",
            "http://localhost:8020",
            "http://127.0.0.1",
        ] {
            assert_eq!(
                OAuthConfiguration::new("client", bad_redirect),
                Err(DatabricksError::InvalidRedirectUrl),
                "{bad_redirect}"
            );
        }

        // Loopback requires explicit port binding before it becomes usable.
        let loopback = OAuthConfiguration::new("omnigent", LOOPBACK_REDIRECT).unwrap();
        assert!(loopback.is_loopback() && !loopback.is_usable());
        assert_eq!(
            loopback.bound_to_port(0),
            Err(DatabricksError::InvalidRedirectUrl)
        );
        let bound = loopback.bound_to_port(49152).unwrap();
        assert!(bound.is_usable() && bound.redirect_uri() == "http://localhost:49152");
        assert!(bound.matches_callback(&Url::parse("http://localhost:49152/?code=1").unwrap()));
        assert!(!bound.matches_callback(&Url::parse("http://localhost:49153/?code=1").unwrap()));
        assert!(!bound.matches_callback(&Url::parse("http://127.0.0.1:49152/?code=1").unwrap()));
    }
}
