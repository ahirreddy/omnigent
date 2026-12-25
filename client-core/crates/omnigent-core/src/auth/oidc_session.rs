//! Pure decisions behind a host's OIDC session lifecycle: which pages are auth routes, which cookies are the server's session cookie, when to renew, and what to tell the user.

use std::collections::HashMap;

use url::Url;

use super::errors::OidcError;
use super::oidc::{OidcServer, OidcSession};
use crate::macros::{pub_enums, pub_structs};
use crate::server_url;

/// A background renewal that could not reach the server tries again after this.
pub const RETRY_DELAY_MS: u64 = 30_000;
/// A sign-in request this soon after a renewal means the server rejected the renewed session.
pub const REJECTED_RENEWAL_WINDOW_MS: u64 = 15_000;

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum OidcAuthRoute => "The server routes a host handles itself instead of loading them." {
        Login => "`<mount>/auth/login`.",
        Logout => "`<mount>/auth/logout`.",
    }
}

impl OidcAuthRoute {
    /// The route `url` is under `server`'s mount, or `None` for any other page or origin.
    #[must_use]
    pub fn for_url(url: &Url, server: &Url) -> Option<Self> {
        if server_url::origin(url) != server_url::origin(server) {
            return None;
        }
        let mount = server_url::mount_path(server);
        let path = url.path();
        let route = path.strip_prefix(mount)?;
        match route {
            "/auth/login" => Some(Self::Login),
            "/auth/logout" => Some(Self::Logout),
            _ => None,
        }
    }
}

/// Whether `url` is an app page of `server`: same origin, under its mount, not an auth route.
#[must_use]
pub fn is_page(url: &Url, server: &Url) -> bool {
    if server_url::origin(url) != server_url::origin(server)
        || OidcAuthRoute::for_url(url, server).is_some()
    {
        return false;
    }
    let mount = server_url::mount_path(server);
    let path = url.path();
    mount.is_empty()
        || path == mount
        || path
            .strip_prefix(mount)
            .is_some_and(|rest| rest.starts_with('/'))
}

/// `SameSite` policy of a cookie the core asks the host to install.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SameSite {
    /// `Lax`.
    Lax,
}

pub_structs! {
    #[derive(Clone, PartialEq, Eq)] pub struct SessionCookie => "A session cookie for the host to install. `Debug` is redacted." {
        pub name: String => "Cookie name.",
        pub value: super::SecretString => "The session token.",
        pub domain: String => "Host-only domain (no leading dot), lower case.",
        pub path: String => "Always `/`.",
        pub secure: bool => "`Secure`; true exactly for https servers.",
        pub http_only: bool => "`HttpOnly`; always true.",
        pub same_site: SameSite => "`SameSite`.",
        pub expires_at_ms: Option<u64> => "Expiry in ms since the Unix epoch; `None` is a session-only cookie.",
    }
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

/// The server's session cookie carrying `session`: host-only, `/`, `HttpOnly`, `SameSite=Lax`, and `Secure` on https.
#[must_use]
pub fn session_cookie(
    session: &OidcSession,
    name: &str,
    server: &OidcServer,
) -> Option<SessionCookie> {
    if !super::is_header_safe_token(session.token.expose()) {
        return None;
    }
    let domain = server.url().host_str()?.to_ascii_lowercase();
    Some(SessionCookie {
        name: name.to_owned(),
        value: session.token.clone(),
        domain,
        path: "/".into(),
        secure: server.is_https(),
        http_only: true,
        same_site: SameSite::Lax,
        expires_at_ms: session.expires_at_ms,
    })
}

/// The session cookie the deprecated ticket flow installs: `__Host-ap_session` and `Secure` on https, `ap_session` on http.
#[must_use]
pub fn ticket_session_cookie(
    server: &OidcServer,
    token: &super::SecretString,
) -> Option<SessionCookie> {
    if !super::ticket::is_jwt_shaped(token.expose()) {
        return None;
    }
    let name = if server.is_https() {
        "__Host-ap_session"
    } else {
        "ap_session"
    };
    session_cookie(
        &OidcSession {
            token: token.clone(),
            expires_at_ms: None,
        },
        name,
        server,
    )
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct StoredCookie => "A cookie as the host's jar reports it." {
        pub name: String => "Name.",
        pub has_value: bool => "Whether the value is non-empty (the value itself never needs to cross into the core).",
        pub domain: String => "Domain as stored, possibly with a leading dot.",
        pub path: String => "Path; empty means `/`.",
        pub secure: bool => "`Secure`.",
        pub expires_at_ms: Option<u64> => "Expiry in ms since the Unix epoch; `None` for a session cookie.",
    }
}

/// Whether a browser would send `cookie` as `server`'s session cookie (RFC 6265): the name, the server's host, `Secure` only to https, a path covering the server's API, and unexpired.
#[must_use]
pub fn is_session_cookie(cookie: &StoredCookie, name: &str, server: &Url, now_ms: u64) -> bool {
    let Some(host) = server.host_str().map(str::to_ascii_lowercase) else {
        return false;
    };
    cookie.name == name
        && cookie.has_value
        && cookie.domain.trim_matches('.').eq_ignore_ascii_case(&host)
        && (!cookie.secure || server.scheme() == "https")
        && server_url::endpoint(server, "/v1/me")
            .is_some_and(|request| path_matches(&cookie.path, request.path()))
        && cookie.expires_at_ms.is_none_or(|expiry| expiry > now_ms)
}

/// RFC 6265 section 5.1.4 path-match.
#[must_use]
pub fn path_matches(cookie_path: &str, request_path: &str) -> bool {
    let cookie_path = if cookie_path.is_empty() {
        "/"
    } else {
        cookie_path
    };
    if request_path == cookie_path {
        return true;
    }
    request_path
        .strip_prefix(cookie_path)
        .is_some_and(|rest| cookie_path.ends_with('/') || rest.starts_with('/'))
}

/// Indices of the cookies in `cookies` that `server` would receive as its session cookie.
#[must_use]
pub fn session_cookies(
    cookies: &[StoredCookie],
    name: &str,
    server: &Url,
    now_ms: u64,
) -> Vec<usize> {
    cookies
        .iter()
        .enumerate()
        .filter(|(_, cookie)| is_session_cookie(cookie, name, server, now_ms))
        .map(|(index, _)| index)
        .collect()
}

/// The index of the server's live session cookie, if the jar holds one it would receive.
#[must_use]
pub fn live_session_cookie(
    cookies: &[StoredCookie],
    name: &str,
    server: &Url,
    now_ms: u64,
) -> Option<usize> {
    session_cookies(cookies, name, server, now_ms)
        .into_iter()
        .next()
}

/// A renewal failure worth remembering: it deleted the grant, so a later prompt would otherwise only see "no stored grant".
#[must_use]
pub fn remembered_renewal_cause(error: &OidcError) -> Option<OidcError> {
    matches!(
        error,
        OidcError::GrantExpired { .. } | OidcError::GrantRejected { .. }
    )
    .then(|| error.clone())
}

/// Whether a failed connect should keep relaunch from reopening the server: only when the server refused the sign-in, as reopening would show the same refusal again.
#[must_use]
pub const fn stops_auto_opening(error: Option<&OidcError>) -> bool {
    matches!(error, Some(OidcError::SignInRefused { .. }))
}

/// The error to explain at the next prompt: a remembered cause replaces "no stored grant".
#[must_use]
pub fn reauthentication_cause(error: &OidcError, remembered: Option<&OidcError>) -> OidcError {
    match (error, remembered) {
        (OidcError::NoStoredGrant { .. }, Some(remembered)) => remembered.clone(),
        _ => error.clone(),
    }
}

/// The "Sign in again?" message for a session that cannot be renewed.
#[must_use]
pub fn reauthentication_message(error: Option<&OidcError>, host: &str) -> String {
    match error {
        Some(error) if !error.is_network_failure() => error.to_string(),
        _ => OidcError::NoStoredGrant {
            host: host.to_owned(),
        }
        .to_string(),
    }
}

/// The Connect screen message after a sign-out; `complete` is false when the grant survived.
#[must_use]
pub fn signed_out_message(host: &str, complete: bool) -> String {
    if complete {
        format!("You're signed out of {host}.")
    } else {
        format!(
            "Couldn't finish signing out of {host}; its saved sign-in may still be used. Connect, then sign out again."
        )
    }
}

/// The reason to keep when the user closes a sign-in sheet that a failed renewal opened: an expired, ended or refused session.
#[must_use]
pub fn cancelled_sign_in_cause(renewal_error: Option<&OidcError>) -> Option<OidcError> {
    match renewal_error {
        Some(
            error @ (OidcError::GrantExpired { .. }
            | OidcError::GrantRejected { .. }
            | OidcError::SessionRejected { .. }),
        ) => Some(error.clone()),
        _ => None,
    }
}

/// Stops renew-and-reload loops: the page asking to sign in again this soon after a renewal means the server rejected the renewed session.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct RenewalGuard {
    last_recovery_at_ms: Option<u64>,
}

impl RenewalGuard {
    /// Records a sign-in request and whether to answer it with a renewal.
    pub const fn should_renew(&mut self, now_ms: u64, renewal_pending: bool) -> bool {
        if !renewal_pending
            && let Some(last) = self.last_recovery_at_ms
            && now_ms.saturating_sub(last) < REJECTED_RENEWAL_WINDOW_MS
        {
            return false;
        }
        self.last_recovery_at_ms = Some(now_ms);
        true
    }
}

/// Per-origin sign-out count, so a renewal or sign-in that started before a sign-out cannot reinstall the session afterwards.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SignOutGenerations {
    generations: HashMap<String, u64>,
}

impl SignOutGenerations {
    /// The generation to capture when work for `origin` starts.
    #[must_use]
    pub fn current(&self, origin: &str) -> u64 {
        self.generations.get(origin).copied().unwrap_or(0)
    }

    /// Records a sign-out of `origin`.
    pub fn sign_out(&mut self, origin: &str) {
        let generation = self.generations.entry(origin.to_owned()).or_insert(0);
        *generation = generation.wrapping_add(1);
    }

    /// Whether work that captured `generation` may still act for `origin`.
    #[must_use]
    pub fn is_current(&self, generation: u64, origin: &str) -> bool {
        self.current(origin) == generation
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::SecretString;
    const NOW: u64 = 1_000_000_000;
    const HOST: &str = "omnigent.example.com";
    fn url(raw: &str) -> Url {
        Url::parse(raw).unwrap()
    }

    #[test]
    fn routes_cookies_renewal_and_error_policy() {
        let s1 = url("https://example.com/omnigent/");
        assert_eq!(
            OidcAuthRoute::for_url(&url("https://example.com/omnigent/auth/login"), &s1),
            Some(OidcAuthRoute::Login)
        );
        assert_eq!(
            OidcAuthRoute::for_url(&url("https://example.com/auth/login"), &s1),
            None
        );
        assert!(
            is_page(&url("https://example.com/omnigent/c/1"), &s1)
                && !is_page(&url("https://example.com/omnigenty/c/1"), &s1)
        );
        let mut g = RenewalGuard::default();
        assert!(
            g.should_renew(1_000_000, false)
                && !g.should_renew(1_014_900, false)
                && g.should_renew(1_016_000, false)
        );
        let mut gens = SignOutGenerations::default();
        let a = gens.current("https://a.example.com");
        gens.sign_out("https://a.example.com");
        assert!(!gens.is_current(a, "https://a.example.com"));
        let hc = "__Host-ap_session";
        let cs = [
            StoredCookie {
                name: hc.into(),
                has_value: true,
                domain: HOST.into(),
                path: "/".into(),
                secure: false,
                expires_at_ms: Some(NOW - 1),
            },
            StoredCookie {
                name: hc.into(),
                has_value: true,
                domain: ".omnigent.example.com".into(),
                path: "/".into(),
                secure: true,
                expires_at_ms: Some(NOW + 60_000),
            },
        ];
        assert_eq!(
            live_session_cookie(&cs, hc, &url("https://omnigent.example.com/"), NOW),
            Some(1)
        );
        assert!(!path_matches("/omnigent", "/omnigentx/v1/me"));
        let https = OidcServer::new("https://Omnigent.Example.com/omnigent/").unwrap();
        let ok = session_cookie(
            &OidcSession {
                token: SecretString::new("s1"),
                expires_at_ms: None,
            },
            hc,
            &https,
        )
        .unwrap();
        assert!(
            ok.secure && ok.http_only && ok.domain == HOST && !format!("{ok:?}").contains("s1")
        );
        assert_eq!(
            ticket_session_cookie(&https, &SecretString::new("aaa.bbb.ccc; Domain=x")),
            None
        );
        let expired = OidcError::GrantExpired { host: HOST.into() };
        assert_eq!(remembered_renewal_cause(&expired), Some(expired.clone()));
        assert_eq!(
            reauthentication_cause(
                &OidcError::NoStoredGrant { host: HOST.into() },
                Some(&expired)
            ),
            expired
        );
        assert!(stops_auto_opening(Some(&OidcError::SignInRefused {
            host: HOST.into(),
            description: None
        })));
    }
}
