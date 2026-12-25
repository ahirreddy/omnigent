//! Build-time OAuth client configuration.

use url::Url;

use super::error::DatabricksError;
use crate::macros::{build, fmt, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    pub const LOOPBACK_REDIRECT: &str = "http://localhost" => "Loopback redirect registered by the desktop client (RFC 8252 §7.3).";
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] enum Loopback { No, Unbound, Bound(u16) }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct OAuthConfiguration => "Validated public OAuth client configuration." {
        client_id: String, redirect_uri: String, redirect: Url, loopback: Loopback,
    }
}

impl OAuthConfiguration {
    methods! {
        /// Validates the build settings.
        /// # Errors
        /// [`DatabricksError::InvalidClientId`] or [`DatabricksError::InvalidRedirectUrl`].
        pub fn new(client_id: &str, redirect_url: &str) -> Result<Self, DatabricksError> {
            if client_id.is_empty() || client_id.contains("$(") || has_space_or_control(client_id) { return Err(DatabricksError::InvalidClientId); }
            let (redirect, loopback) = if redirect_url == LOOPBACK_REDIRECT {
                (Url::parse(redirect_url).map_err(|_| DatabricksError::InvalidRedirectUrl)?, Loopback::Unbound)
            } else {
                (parse_redirect(redirect_url).ok_or(DatabricksError::InvalidRedirectUrl)?, Loopback::No)
            };
            Ok(build! { Self { client_id: client_id.to_owned(), redirect_uri: redirect_url.to_owned(), redirect, loopback } })
        }
        #[must_use] pub const fn is_loopback(&self) -> bool => "Whether redirect is loopback." { !matches!(self.loopback, Loopback::No) }
        #[must_use] pub const fn is_usable(&self) -> bool => "Whether HTTPS or bound loopback." { !matches!(self.loopback, Loopback::Unbound) }
        /// Binds a loopback client to `port`.
        /// # Errors
        /// [`DatabricksError::InvalidRedirectUrl`] for HTTPS or port 0.
        pub fn bound_to_port(&self, port: u16) -> Result<Self, DatabricksError> {
            if !self.is_loopback() || port == 0 { return Err(DatabricksError::InvalidRedirectUrl); }
            let redirect_uri = fmt! { "{LOOPBACK_REDIRECT}:{port}" };
            let redirect = Url::parse(&redirect_uri).map_err(|_| DatabricksError::InvalidRedirectUrl)?;
            Ok(build! { Self { client_id: self.client_id.clone(), redirect_uri, redirect, loopback: Loopback::Bound(port) } })
        }
        #[must_use] pub fn client_id(&self) -> &str => "Public client id." { &self.client_id }
        #[must_use] pub fn redirect_uri(&self) -> &str => "Configured redirect URI." { &self.redirect_uri }
        #[must_use] pub const fn redirect_url(&self) -> &Url => "Parsed redirect URL." { &self.redirect }
        #[must_use] pub fn callback_host(&self) -> &str => "Callback host to intercept." { self.redirect.host_str().unwrap_or_default() }
        #[must_use] pub fn callback_path(&self) -> &str => "Callback path to intercept." { self.redirect.path() }
        #[must_use] pub fn matches_callback(&self, url: &Url) -> bool => "Whether `url` matches this client's callback." {
            self.is_usable() && url.scheme() == self.redirect.scheme()
                && url.host_str().zip(self.redirect.host_str()).is_some_and(|(a, e)| a.eq_ignore_ascii_case(e))
                && url.port_or_known_default() == self.redirect.port_or_known_default()
                && url.path() == self.redirect.path() && url.username().is_empty() && url.password().is_none() && url.fragment().is_none()
        }
        #[must_use] pub fn is_redirect_page(&self, url: &Url) -> bool => "Whether `url` is the redirect page itself." {
            url.origin() == self.redirect.origin() && url.path() == self.redirect.path()
        }
    }
}

methods! {
    fn has_space_or_control(value: &str) -> bool { value.chars().any(|c| c.is_whitespace() || c.is_control()) }
    fn parse_redirect(raw: &str) -> Option<Url> {
        if raw.contains("$(") || has_space_or_control(raw) { return None; }
        let (scheme, rest) = raw.split_once("://")?;
        if !scheme.eq_ignore_ascii_case("https") || !rest.contains('/') { return None; }
        let url = Url::parse(raw).ok()?;
        let valid = url.scheme() == "https" && url.host_str().is_some_and(|h| !h.is_empty())
            && url.username().is_empty() && url.password().is_none()
            && url.port().is_none_or(|p| p == 443) && url.query().is_none() && url.fragment().is_none();
        valid.then_some(url)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, eqs};
    const REDIRECT: &str = "https://login.databricks.com/mobile-redirect";
    #[test]
    fn https_and_loopback_configs_validate_client_id_redirects_and_callbacks() {
        use DatabricksError as E;
        let u = |s: &str| Url::parse(s).unwrap();
        let cfg = OAuthConfiguration::new("custom-client", REDIRECT).unwrap();
        for bad_id in ["", " ", "client\nvalue", "$(DATABRICKS_OAUTH_CLIENT_ID)"] {
            assert_eq!(
                OAuthConfiguration::new(bad_id, REDIRECT),
                Err(E::InvalidClientId)
            );
        }
        for bad_r in "http://example.com/callback https://example.com https://example.com:8443/callback https://example.com/callback?next=foo http://localhost:8020 http://127.0.0.1".split(' ').chain([""]) {
            assert_eq!(OAuthConfiguration::new("client", bad_r), Err(E::InvalidRedirectUrl), "{bad_r}");
        }
        let loopback = OAuthConfiguration::new("omnigent", LOOPBACK_REDIRECT).unwrap();
        let bound = loopback.bound_to_port(49152).unwrap();
        asserts! {
            !cfg.is_loopback(); cfg.is_usable(); cfg.matches_callback(&u("https://LOGIN.databricks.com:443/mobile-redirect?code=1"));
            !cfg.matches_callback(&u("https://other.example.com/mobile-redirect"));
            loopback.is_loopback(); !loopback.is_usable(); bound.is_usable();
            bound.matches_callback(&u("http://localhost:49152/?code=1"));
            !bound.matches_callback(&u("http://localhost:49153/?code=1"));
            !bound.matches_callback(&u("http://127.0.0.1:49152/?code=1"));
        }
        eqs! {
            (cfg.client_id(), cfg.callback_host(), cfg.callback_path()) => ("custom-client", "login.databricks.com", "/mobile-redirect");
            (cfg.bound_to_port(1234), loopback.bound_to_port(0), bound.redirect_uri()) => (Err(E::InvalidRedirectUrl), Err(E::InvalidRedirectUrl), "http://localhost:49152");
        }
    }
}
