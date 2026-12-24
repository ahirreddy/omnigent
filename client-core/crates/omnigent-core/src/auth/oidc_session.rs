//! Pure decisions behind a host's OIDC session lifecycle: which pages are auth routes, which
//! cookies are the server's session cookie, when to renew, and what to tell the user.
//!
//! Port of web/ios `OidcWebSession`, `OidcAuthRoute`, `OidcRenewalGuard`,
//! `OidcSignOutGenerations` and `OidcSessionToken.sessionCookie`. The cookie jar and web view stay
//! in Swift; these functions take plain cookie descriptions.

use std::collections::HashMap;

use url::Url;

use super::errors::OidcError;
use super::oidc::{OidcServer, OidcSession};
use crate::server_url;

/// A background renewal that could not reach the server tries again after this.
pub const RETRY_DELAY_MS: u64 = 30_000;
/// A sign-in request this soon after a renewal means the server rejected the renewed session.
pub const REJECTED_RENEWAL_WINDOW_MS: u64 = 15_000;

/// The server routes a host handles itself instead of loading them.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OidcAuthRoute {
    /// `<mount>/auth/login`.
    Login,
    /// `<mount>/auth/logout`.
    Logout,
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

/// A session cookie for the host to install. `Debug` is redacted.
#[derive(Clone, PartialEq, Eq)]
pub struct SessionCookie {
    /// Cookie name.
    pub name: String,
    /// The session token.
    pub value: super::SecretString,
    /// Host-only domain (no leading dot), lower case.
    pub domain: String,
    /// Always `/`.
    pub path: String,
    /// `Secure`; true exactly for https servers.
    pub secure: bool,
    /// `HttpOnly`; always true.
    pub http_only: bool,
    /// `SameSite`.
    pub same_site: SameSite,
    /// Expiry in ms since the Unix epoch; `None` is a session-only cookie.
    pub expires_at_ms: Option<u64>,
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

/// The server's session cookie carrying `session`: host-only, `/`, `HttpOnly`, `SameSite=Lax`, and
/// `Secure` on https. `None` when the token is not cookie-safe.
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

/// The session cookie the deprecated ticket flow installs: `__Host-ap_session` and `Secure` on
/// https, `ap_session` on http. `None` for a token that is not JWT-shaped.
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

/// A cookie as the host's jar reports it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoredCookie {
    /// Name.
    pub name: String,
    /// Whether the value is non-empty (the value itself never needs to cross into the core).
    pub has_value: bool,
    /// Domain as stored, possibly with a leading dot.
    pub domain: String,
    /// Path; empty means `/`.
    pub path: String,
    /// `Secure`.
    pub secure: bool,
    /// Expiry in ms since the Unix epoch; `None` for a session cookie.
    pub expires_at_ms: Option<u64>,
}

/// Whether a browser would send `cookie` as `server`'s session cookie (RFC 6265): the name, the
/// server's host, `Secure` only to https, a path covering the server's API, and unexpired.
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

/// A renewal failure worth remembering: it deleted the grant, so a later prompt would otherwise
/// only see "no stored grant".
#[must_use]
pub fn remembered_renewal_cause(error: &OidcError) -> Option<OidcError> {
    matches!(
        error,
        OidcError::GrantExpired { .. } | OidcError::GrantRejected { .. }
    )
    .then(|| error.clone())
}

/// Whether a failed connect should keep relaunch from reopening the server: only when the server
/// refused the sign-in, as reopening would show the same refusal again.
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

/// The "Sign in again?" message for a session that cannot be renewed. `None` stands for a
/// non-OIDC error (such as a cancelled task), which reads as "sign in to continue".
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
            "Couldn't finish signing out of {host}; its saved sign-in may still be used. Connect, \
             then sign out again."
        )
    }
}

/// The reason to keep when the user closes a sign-in sheet that a failed renewal opened: an
/// expired, ended or refused session. `None` when there was simply no sign-in to renew.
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

/// Stops renew-and-reload loops: the page asking to sign in again this soon after a renewal means
/// the server rejected the renewed session.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct RenewalGuard {
    last_recovery_at_ms: Option<u64>,
}

impl RenewalGuard {
    /// Records a sign-in request and whether to answer it with a renewal. A request that joins a
    /// renewal still in flight is always answered by it, and restarts the window.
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

/// Per-origin sign-out count, so a renewal or sign-in that started before a sign-out cannot
/// reinstall the session afterwards.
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

    fn route(address: &str, server: &str) -> Option<OidcAuthRoute> {
        OidcAuthRoute::for_url(&url(address), &url(server))
    }

    fn cookie(
        name: &str,
        host: &str,
        expires_in_ms: i64,
        secure: bool,
        path: &str,
    ) -> StoredCookie {
        StoredCookie {
            name: name.into(),
            has_value: true,
            domain: host.into(),
            path: path.into(),
            secure,
            expires_at_ms: Some(NOW.saturating_add_signed(expires_in_ms)),
        }
    }

    #[test]
    fn auth_routes_and_pages_respect_origin_and_mount_prefix() {
        assert_eq!(
            route(
                "https://omnigent.example.com/auth/login?next=%2Fc",
                "https://omnigent.example.com"
            ),
            Some(OidcAuthRoute::Login)
        );
        assert_eq!(
            route(
                "https://OMNIGENT.example.com/auth/logout",
                "https://omnigent.example.com"
            ),
            Some(OidcAuthRoute::Logout)
        );
        assert_eq!(
            route(
                "https://example.com/omnigent/auth/login",
                "https://example.com/omnigent/"
            ),
            Some(OidcAuthRoute::Login)
        );
        assert_eq!(
            route(
                "https://example.com/auth/login",
                "https://example.com/omnigent/"
            ),
            None
        );
        for other in [
            "https://omnigent.example.com/auth/login/",
            "http://omnigent.example.com/auth/login",
            "https://idp.example.com/auth/login",
        ] {
            assert_eq!(route(other, "https://omnigent.example.com"), None);
        }

        let mounted = url("https://example.com/omnigent");
        assert!(is_page(
            &url("https://example.com/omnigent/c/conv_1"),
            &mounted
        ));
        assert!(!is_page(
            &url("https://example.com/omnigenty/c/x"),
            &mounted
        ));
        assert!(!is_page(
            &url("https://example.com/omnigent/auth/login"),
            &mounted
        ));
    }

    #[test]
    fn renewal_guard_generations_and_delay_margins() {
        use crate::auth::{MAX_RENEWAL_DELAY_MS, renewal_delay_ms};

        let mut guard = RenewalGuard::default();
        assert!(guard.should_renew(1_000_000, false));
        assert!(!guard.should_renew(1_014_900, false));
        // Joining a pending renewal restarts the 15s window.
        assert!(guard.should_renew(1_001_000, true));
        assert!(!guard.should_renew(1_015_000, false));
        assert!(guard.should_renew(1_016_000, false));

        let mut gens = SignOutGenerations::default();
        let a = gens.current("https://a.example.com");
        let b = gens.current("https://b.example.com");
        gens.sign_out("https://a.example.com");
        assert!(!gens.is_current(a, "https://a.example.com"));
        assert!(gens.is_current(b, "https://b.example.com"));

        assert_eq!(
            renewal_delay_ms(NOW + 8 * 3_600_000, NOW),
            8 * 3_600_000 - 60_000
        );
        assert_eq!(renewal_delay_ms(NOW + 100_000, NOW), 80_000);
        assert_eq!(renewal_delay_ms(NOW - 1, NOW), 0);
        assert_eq!(renewal_delay_ms(u64::MAX, NOW), MAX_RENEWAL_DELAY_MS);
    }

    #[test]
    fn session_cookie_matching_checks_name_host_expiry_scheme_and_mount() {
        let server = url("https://omnigent.example.com/");
        let cookies = [
            cookie(
                "__Host-ap_session",
                "omnigent.example.com",
                -1_000,
                false,
                "/",
            ),
            cookie("__Host-ap_session", "other.example.com", 60_000, false, "/"),
            cookie(
                "__Host-ap_session",
                ".omnigent.example.com",
                60_000,
                false,
                "/",
            ),
        ];
        assert_eq!(
            live_session_cookie(&cookies, "__Host-ap_session", &server, NOW),
            Some(2)
        );
        let empty = StoredCookie {
            has_value: false,
            ..cookies[2].clone()
        };
        assert!(!is_session_cookie(
            &empty,
            "__Host-ap_session",
            &server,
            NOW
        ));
        assert!(!is_session_cookie(
            &cookies[2],
            "__Host-ap_session",
            &url("data:text/plain,x"),
            NOW
        ));

        // Secure cookie is withheld from http; cookie path must cover mounted API.
        let secure = [cookie("ap_session", "localhost", 60_000, true, "/")];
        assert_eq!(
            live_session_cookie(&secure, "ap_session", &url("http://localhost:6767/"), NOW),
            None
        );
        assert_eq!(
            live_session_cookie(&secure, "ap_session", &url("https://localhost:8443/"), NOW),
            Some(0)
        );

        let mounted = url("https://omnigent.example.com/omnigent/");
        let path_cookies = [
            cookie("ap_session", "omnigent.example.com", 60_000, false, "/omni"),
            cookie(
                "ap_session",
                "omnigent.example.com",
                60_000,
                false,
                "/omnigent",
            ),
        ];
        assert_eq!(
            session_cookies(&path_cookies, "ap_session", &mounted, NOW),
            vec![1]
        );
        assert!(!path_matches("/omnigent", "/omnigentx/v1/me"));
    }

    #[test]
    fn session_and_ticket_cookies_enforce_prefix_security_and_reject_injection() {
        let https = OidcServer::new("https://Omnigent.Example.com/omnigent/").unwrap();
        let secure = session_cookie(
            &OidcSession {
                token: SecretString::new("session-1"),
                expires_at_ms: Some(NOW + 3_600_000),
            },
            "__Host-ap_session",
            &https,
        )
        .unwrap();
        assert!(secure.secure && secure.http_only && secure.same_site == SameSite::Lax);
        assert_eq!(secure.domain, "omnigent.example.com");
        assert!(!format!("{secure:?}").contains("session-1"));
        assert_eq!(
            session_cookie(
                &OidcSession {
                    token: SecretString::new("a;b"),
                    expires_at_ms: None
                },
                "ap_session",
                &https
            ),
            None
        );

        let ticket_https =
            ticket_session_cookie(&https, &SecretString::new("aaa.bbb.ccc")).unwrap();
        assert!(ticket_https.name == "__Host-ap_session" && ticket_https.secure);
        assert_eq!(
            ticket_session_cookie(&https, &SecretString::new("aaa.bbb.ccc; Domain=x")),
            None
        );
        let http = OidcServer::new("http://localhost:6767").unwrap();
        let ticket_http = ticket_session_cookie(&http, &SecretString::new("aaa.bbb.ccc")).unwrap();
        assert!(ticket_http.name == "ap_session" && !ticket_http.secure);
    }

    #[test]
    fn error_policy_helpers_classify_auto_open_renewal_and_cancel_causes() {
        let expired = OidcError::GrantExpired { host: HOST.into() };
        let rejected = OidcError::GrantRejected { host: HOST.into() };
        let no_grant = OidcError::NoStoredGrant { host: HOST.into() };
        let network = OidcError::Network {
            host: HOST.into(),
            cause: crate::auth::errors::NetworkCause::Status(502),
        };
        assert!(stops_auto_opening(Some(&OidcError::SignInRefused {
            host: HOST.into(),
            description: None
        })));
        assert!(!stops_auto_opening(Some(&expired)) && !stops_auto_opening(None));

        assert_eq!(remembered_renewal_cause(&expired), Some(expired.clone()));
        assert_eq!(remembered_renewal_cause(&network), None);
        assert_eq!(reauthentication_cause(&no_grant, Some(&expired)), expired);
        assert!(reauthentication_message(Some(&rejected), HOST).contains("ended your session"));
        assert!(network.is_network_failure() && !expired.is_network_failure());
        assert_eq!(cancelled_sign_in_cause(Some(&expired)), Some(expired));
        assert_eq!(cancelled_sign_in_cause(Some(&no_grant)), None);
        assert!(signed_out_message(HOST, true).contains("signed out"));
        assert!(signed_out_message(HOST, false).starts_with("Couldn't finish signing out"));
    }
}
