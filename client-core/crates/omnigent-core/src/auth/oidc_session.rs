//! Pure decisions behind a host's OIDC session lifecycle: auth routes, session cookies, renewal guards, and user messaging.

use std::collections::HashMap;

use url::Url;

use super::errors::OidcError;
use super::oidc::{OidcServer, OidcSession};
use crate::macros::{build, choose, fmt, lut, methods, pub_consts, pub_enums, pub_structs};
use crate::server_url;

pub_consts! {
    pub const RETRY_DELAY_MS: u64 = 30_000 => "Retry delay for a background renewal that could not reach the server.";
    pub const REJECTED_RENEWAL_WINDOW_MS: u64 = 15_000 => "Window within which a sign-in request means a renewed session was rejected.";
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum OidcAuthRoute { Login, Logout }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum SameSite { Lax }
}

pub_structs! {
    #[derive(Clone, PartialEq, Eq)] pub struct SessionCookie { pub name: String, pub value: super::SecretString, pub domain: String, pub path: String, pub secure: bool, pub http_only: bool, pub same_site: SameSite, pub expires_at_ms: Option<u64> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct StoredCookie { pub name: String, pub has_value: bool, pub domain: String, pub path: String, pub secure: bool, pub expires_at_ms: Option<u64> }
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq)] pub struct RenewalGuard => "Stops renew-and-reload loops." { last_recovery_at_ms: Option<u64> }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct SignOutGenerations => "Per-origin sign-out count preventing stale renewals from reinstalling a session." { generations: HashMap<String, u64> }
}

impl std::fmt::Debug for SessionCookie {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SessionCookie")
            .field("name", &self.name)
            .field("domain", &self.domain)
            .field("secure", &self.secure)
            .finish_non_exhaustive()
    }
}

impl OidcAuthRoute {
    methods! {
        #[must_use] pub fn for_url(url: &Url, server: &Url) -> Option<Self> => "The route `url` is under `server`'s mount." {
            if server_url::origin(url) != server_url::origin(server) { return None; }
            lut! { url.path().strip_prefix(server_url::mount_path(server))?;
                "/auth/login" => Some(Self::Login); "/auth/logout" => Some(Self::Logout); _ => None;
            }
        }
    }
}

impl RenewalGuard {
    methods! {
        pub const fn should_renew(&mut self, now_ms: u64, renewal_pending: bool) -> bool => "Records a sign-in request and whether to answer with renewal." {
            if !renewal_pending && let Some(last) = self.last_recovery_at_ms && now_ms.saturating_sub(last) < REJECTED_RENEWAL_WINDOW_MS { return false; }
            self.last_recovery_at_ms = Some(now_ms);
            true
        }
    }
}

impl SignOutGenerations {
    methods! {
        #[must_use] pub fn current(&self, origin: &str) -> u64 => "Generation to capture when work for `origin` starts." { self.generations.get(origin).copied().unwrap_or(0) }
        pub fn sign_out(&mut self, origin: &str) => "Records a sign-out of `origin`." { let g = self.generations.entry(origin.to_owned()).or_insert(0); *g = g.wrapping_add(1); }
        #[must_use] pub fn is_current(&self, generation: u64, origin: &str) -> bool => "Whether `generation` may still act for `origin`." { self.current(origin) == generation }
    }
}

methods! {
    #[must_use] pub fn is_page(url: &Url, server: &Url) -> bool => "Whether `url` is an app page of `server`." {
        if server_url::origin(url) != server_url::origin(server) || OidcAuthRoute::for_url(url, server).is_some() { return false; }
        let (mount, path) = (server_url::mount_path(server), url.path());
        mount.is_empty() || path == mount || path.strip_prefix(mount).is_some_and(|r| r.starts_with('/'))
    }
    #[must_use] pub fn session_cookie(session: &OidcSession, name: &str, server: &OidcServer) -> Option<SessionCookie> => "Host-only session cookie carrying `session`." {
        if !super::is_header_safe_token(session.token.expose()) { return None; }
        Some(build! { SessionCookie {
            name: name.to_owned(), value: session.token.clone(), domain: server.url().host_str()?.to_ascii_lowercase(),
            path: "/".into(), secure: server.is_https(), http_only: true, same_site: SameSite::Lax, expires_at_ms: session.expires_at_ms,
        } })
    }
    #[must_use] pub fn ticket_session_cookie(server: &OidcServer, token: &super::SecretString) -> Option<SessionCookie> => "Session cookie for deprecated ticket flow." {
        if !super::ticket::is_jwt_shaped(token.expose()) { return None; }
        let name = choose! { server.is_https() => "__Host-ap_session"; "ap_session" };
        session_cookie(&build! { OidcSession { token: token.clone(), expires_at_ms: None } }, name, server)
    }
    #[must_use] pub fn is_session_cookie(cookie: &StoredCookie, name: &str, server: &Url, now_ms: u64) -> bool => "Whether a browser would send `cookie` as `server`'s session cookie." {
        let Some(host) = server.host_str().map(str::to_ascii_lowercase) else { return false; };
        cookie.name == name && cookie.has_value && cookie.domain.trim_matches('.').eq_ignore_ascii_case(&host)
            && (!cookie.secure || server.scheme() == "https")
            && server_url::endpoint(server, "/v1/me").is_some_and(|r| path_matches(&cookie.path, r.path()))
            && cookie.expires_at_ms.is_none_or(|e| e > now_ms)
    }
    #[must_use] pub fn path_matches(cookie_path: &str, request_path: &str) -> bool => "RFC 6265 section 5.1.4 path-match." {
        let cp = choose! { cookie_path.is_empty() => "/"; cookie_path };
        request_path == cp || request_path.strip_prefix(cp).is_some_and(|r| cp.ends_with('/') || r.starts_with('/'))
    }
    #[must_use] pub fn session_cookies(cookies: &[StoredCookie], name: &str, server: &Url, now_ms: u64) -> Vec<usize> => "Indices of `cookies` `server` would receive." {
        cookies.iter().enumerate().filter(|(_, c)| is_session_cookie(c, name, server, now_ms)).map(|(i, _)| i).collect()
    }
    #[must_use] pub fn live_session_cookie(cookies: &[StoredCookie], name: &str, server: &Url, now_ms: u64) -> Option<usize> => "First live session cookie index." {
        session_cookies(cookies, name, server, now_ms).into_iter().next()
    }
    #[must_use] pub fn remembered_renewal_cause(error: &OidcError) -> Option<OidcError> => "Renewal failure that deleted the grant." {
        matches!(error, OidcError::GrantExpired { .. } | OidcError::GrantRejected { .. }).then(|| error.clone())
    }
    #[must_use] pub const fn stops_auto_opening(error: Option<&OidcError>) -> bool => "Whether failed connect stops auto-reopen." {
        matches!(error, Some(OidcError::SignInRefused { .. }))
    }
    #[must_use] pub fn reauthentication_cause(error: &OidcError, remembered: Option<&OidcError>) -> OidcError => "Error to explain at the next prompt." {
        lut! { (error, remembered); (OidcError::NoStoredGrant { .. }, Some(r)) => r.clone(); _ => error.clone(); }
    }
    #[must_use] pub fn reauthentication_message(error: Option<&OidcError>, host: &str) -> String => "Sign-in-again prompt message." {
        lut! { error; Some(e) if !e.is_network_failure() => e.to_string(); _ => OidcError::NoStoredGrant { host: host.to_owned() }.to_string(); }
    }
    #[must_use] pub fn signed_out_message(host: &str, complete: bool) -> String => "Connect screen message after sign-out." {
        choose! { complete => fmt! { "You're signed out of {host}." }; fmt! { "Couldn't finish signing out of {host}; its saved sign-in may still be used. Connect, then sign out again." } }
    }
    #[must_use] pub fn cancelled_sign_in_cause(renewal_error: Option<&OidcError>) -> Option<OidcError> => "Reason to keep when closing a renewal sign-in sheet." {
        lut! { renewal_error;
            Some(e @ (OidcError::GrantExpired { .. } | OidcError::GrantRejected { .. } | OidcError::SessionRejected { .. })) => Some(e.clone());
            _ => None;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::SecretString;
    use crate::testing::{asserts, eqs};
    const NOW: u64 = 1_000_000_000;
    const HOST: &str = "omnigent.example.com";
    fn url(raw: &str) -> Url {
        Url::parse(raw).unwrap()
    }

    #[test]
    fn routes_cookies_renewal_and_error_policy() {
        let (s1, mut g, mut gens) = (
            url("https://example.com/omnigent/"),
            RenewalGuard::default(),
            SignOutGenerations::default(),
        );
        let a = gens.current("https://a.example.com");
        gens.sign_out("https://a.example.com");
        let hc = "__Host-ap_session";
        let ck = |domain: &str, secure, expires_at_ms| build! { StoredCookie { name: hc.into(), has_value: true, domain: domain.into(), path: "/".into(), secure, expires_at_ms: Some(expires_at_ms) } };
        let cs = [
            ck(HOST, false, NOW - 1),
            ck(".omnigent.example.com", true, NOW + 60_000),
        ];
        let https = OidcServer::new("https://Omnigent.Example.com/omnigent/").unwrap();
        let ok = session_cookie(
            &build! { OidcSession { token: SecretString::new("s1"), expires_at_ms: None } },
            hc,
            &https,
        )
        .unwrap();
        let expired = OidcError::GrantExpired { host: HOST.into() };
        asserts! {
            is_page(&url("https://example.com/omnigent/c/1"), &s1); !is_page(&url("https://example.com/omnigenty/c/1"), &s1);
            g.should_renew(1_000_000, false); !g.should_renew(1_014_900, false); g.should_renew(1_016_000, false);
            !gens.is_current(a, "https://a.example.com"); !path_matches("/omnigent", "/omnigentx/v1/me");
            ok.secure && ok.http_only && ok.domain == HOST && !format!("{ok:?}").contains("s1");
            stops_auto_opening(Some(&OidcError::SignInRefused { host: HOST.into(), description: None }));
        }
        eqs! {
            OidcAuthRoute::for_url(&url("https://example.com/omnigent/auth/login"), &s1) => Some(OidcAuthRoute::Login);
            OidcAuthRoute::for_url(&url("https://example.com/auth/login"), &s1) => None;
            live_session_cookie(&cs, hc, &url("https://omnigent.example.com/"), NOW) => Some(1);
            ticket_session_cookie(&https, &SecretString::new("aaa.bbb.ccc; Domain=x")) => None;
            remembered_renewal_cause(&expired) => Some(expired.clone());
            reauthentication_cause(&OidcError::NoStoredGrant { host: HOST.into() }, Some(&expired)) => expired;
        }
    }
}
