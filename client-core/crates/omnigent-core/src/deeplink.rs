//! `omnigent://` deep links and the server-origin grammar they share with managed preferences.
//!
//! Port of the macOS desktop parser (`apps/apple/Packages/OmnigentDesktop/Sources/OmnigentDesktop/
//! Routing/{DeepLink,ServerOrigin}.swift`), which was itself ported from
//! `web/electron/src/deepLink.js`, plus the iOS parser in `web/ios/Omnigent/DeepLink.swift`.
//!
//! A link names a server by `host[:port]` and carries no http/https. The scheme is inferred the way
//! the connect screen infers it: `http` for loopback, `https` for anything else. Workspace mounts
//! such as `/omnigent` are not part of the link; they are discovered from the server.
//!
//! # Desktop, iOS and Electron
//!
//! The two native shells accept different links. [`DeepLinkPolicy`] selects one:
//!
//! | | [`DeepLinkPolicy::Desktop`] | [`DeepLinkPolicy::Ios`] |
//! |---|---|---|
//! | `omnigent://host` and `omnigent://host/` | [`DeepLinkRoute::Home`] | rejected |
//! | session id characters (after percent-decoding) | rejects `?`, `#`, `/`, `.`, `%`, C0 and DEL | same |
//! | stray `%` (`%zz`) in a session id | rejected | rejected |
//! | `desktop_ack` query | parsed and validated | ignored |
//!
//! Both policies share the strict origin grammar from the desktop parser: credentials, numeric
//! hosts other than canonical dotted quads (`0x7f000001`, `2130706433`, `1.2.3`, `127.0.0.01`),
//! percent-encoded and non-ASCII hosts are rejected. This is stricter than the iOS Swift parser,
//! which took `URL.host` from Foundation and so accepted `omnigent://trusted@evil/c/x` as `evil`.
//! The tightening is deliberate.
//!
//! Electron (`parseOmnigentDeepLink`) differs from both: it returns `null` instead of a typed
//! error, forwards the path still percent-encoded and with its trailing slash, takes the host from
//! WHATWG `URL` (which drops credentials, canonicalizes numeric hosts and applies IDNA), and leaves
//! `desktop_ack` to `acceptCliDeepLink`, which treats a malformed value as "do not handle".

use std::fmt;

use url::Url;

/// The URL scheme the apps register for deep links.
pub const SCHEME: &str = "omnigent";

/// Query parameter carrying the CLI acknowledgment, `<port>:<64 lowercase hex>`.
pub const ACKNOWLEDGMENT_PARAMETER: &str = "desktop_ack";

/// Hosts that run on this machine. They default to `http`, everything else to `https`.
pub const LOOPBACK_HOSTS: [&str; 3] = ["localhost", "127.0.0.1", "[::1]"];

// MARK: - Server origin

/// Why a scheme, host or port does not form a usable server origin.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ServerOriginError {
    /// The scheme is not `http` or `https`. Carries the lowercased scheme (empty when missing).
    UnsupportedScheme(String),
    /// The host is empty.
    MissingHost,
    /// The host contains characters outside a DNS name, canonical IPv4 address or bracketed IPv6
    /// literal, or is an ambiguous numeric host.
    InvalidHost(String),
    /// The port is not a decimal number from 0 to 65535.
    InvalidPort(String),
    /// The origin includes a user name or password.
    CredentialsNotAllowed,
}

impl fmt::Display for ServerOriginError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnsupportedScheme(scheme) => write!(f, "unsupported scheme '{scheme}'"),
            Self::MissingHost => f.write_str("missing host"),
            Self::InvalidHost(host) => write!(f, "invalid host '{host}'"),
            Self::InvalidPort(port) => write!(f, "invalid port '{port}'"),
            Self::CredentialsNotAllowed => f.write_str("credentials are not allowed"),
        }
    }
}

impl std::error::Error for ServerOriginError {}

/// An origin scheme.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum OriginScheme {
    /// Plain HTTP, used for loopback servers.
    Http,
    /// TLS.
    Https,
}

impl OriginScheme {
    /// `"http"` or `"https"`.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Http => "http",
            Self::Https => "https",
        }
    }

    /// The port omitted from a serialized origin.
    #[must_use]
    pub const fn default_port(self) -> u16 {
        match self {
            Self::Http => 80,
            Self::Https => 443,
        }
    }

    /// Parses a scheme case-insensitively.
    ///
    /// # Errors
    ///
    /// [`ServerOriginError::UnsupportedScheme`] for anything but http and https.
    pub fn parse(raw: &str) -> Result<Self, ServerOriginError> {
        let lowered = raw.to_lowercase();
        match lowered.as_str() {
            "http" => Ok(Self::Http),
            "https" => Ok(Self::Https),
            _ => Err(ServerOriginError::UnsupportedScheme(lowered)),
        }
    }
}

/// An http(s) origin: scheme, lowercased host and non-default port, as in WHATWG `URL.origin`.
///
/// Windows, deep links, notifications and managed preferences compare servers by origin, so two
/// spellings of one server (`HTTPS://Example.com:443` and `https://example.com`) are equal.
#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct ServerOrigin {
    scheme: OriginScheme,
    host: String,
    port: Option<u16>,
}

impl ServerOrigin {
    /// Validates and normalizes an origin. The scheme's default port is dropped.
    ///
    /// `host` is a DNS name, canonical dotted IPv4 address or bracketed IPv6 literal; ASCII case
    /// is folded.
    ///
    /// # Errors
    ///
    /// [`ServerOriginError`] when the host is invalid.
    pub fn new(
        scheme: OriginScheme,
        host: &str,
        port: Option<u16>,
    ) -> Result<Self, ServerOriginError> {
        Ok(Self {
            scheme,
            host: normalized_host(host)?,
            port: port.filter(|port| *port != scheme.default_port()),
        })
    }

    /// Parses a serialized origin such as `https://example.com:8443`, optionally with one trailing
    /// `/`.
    ///
    /// # Errors
    ///
    /// [`ServerOriginError`] when it is not a bare http(s) origin.
    pub fn parse(serialized: &str) -> Result<Self, ServerOriginError> {
        let Some((raw_scheme, authority)) = serialized.split_once("://") else {
            return Err(ServerOriginError::UnsupportedScheme(serialized.to_owned()));
        };
        let scheme = OriginScheme::parse(raw_scheme)?;
        let authority = authority.strip_suffix('/').unwrap_or(authority);
        let (host, port) = split_authority(authority)?;
        Self::new(scheme, host, port)
    }

    /// The origin of an absolute http(s) URL string. Paths, queries and fragments are ignored.
    ///
    /// The authority is checked with the same grammar as [`ServerOrigin::new`], not reinterpreted
    /// the way WHATWG `URL` would (so `https://0x7f000001` is rejected rather than read as
    /// `127.0.0.1`).
    ///
    /// # Errors
    ///
    /// [`ServerOriginError`] for other schemes, credentials or an invalid host or port.
    pub fn from_url_str(raw: &str) -> Result<Self, ServerOriginError> {
        let parts = UrlParts::split(raw)
            .ok_or_else(|| ServerOriginError::UnsupportedScheme(String::new()))?;
        let scheme = OriginScheme::parse(parts.scheme)?;
        let authority = parts.authority.ok_or(ServerOriginError::MissingHost)?;
        if authority.contains('@') {
            return Err(ServerOriginError::CredentialsNotAllowed);
        }
        let (host, port) = split_authority(authority)?;
        Self::new(scheme, host, port)
    }

    /// The scheme the link-style `host[:port]` gets: `http` for loopback, otherwise `https`.
    ///
    /// `normalized_host` must already be folded by [`ServerOrigin::new`].
    #[must_use]
    pub fn inferred_scheme(normalized_host: &str) -> OriginScheme {
        if LOOPBACK_HOSTS.contains(&normalized_host) {
            OriginScheme::Http
        } else {
            OriginScheme::Https
        }
    }

    /// The scheme.
    #[must_use]
    pub const fn scheme(&self) -> OriginScheme {
        self.scheme
    }

    /// Lowercased host; IPv6 literals keep their brackets, for example `[::1]`.
    #[must_use]
    pub fn host(&self) -> &str {
        &self.host
    }

    /// Explicit port, or `None` when it is the scheme's default.
    #[must_use]
    pub const fn port(&self) -> Option<u16> {
        self.port
    }

    /// Whether the host is this machine.
    #[must_use]
    pub fn is_loopback(&self) -> bool {
        LOOPBACK_HOSTS.contains(&self.host.as_str())
    }

    /// `host[:port]`, the form a deep link carries and a server label shows.
    #[must_use]
    pub fn authority(&self) -> String {
        self.port
            .map_or_else(|| self.host.clone(), |port| format!("{}:{port}", self.host))
    }

    /// `scheme://host[:port]` with no trailing slash, matching WHATWG `URL.origin`.
    #[must_use]
    pub fn serialized(&self) -> String {
        format!("{}://{}", self.scheme.as_str(), self.authority())
    }
}

impl fmt::Display for ServerOrigin {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.serialized())
    }
}

/// Splits `host[:port]`. An empty port (`host:`) means the default, as in WHATWG URL.
pub(crate) fn split_authority(authority: &str) -> Result<(&str, Option<u16>), ServerOriginError> {
    if authority.is_empty() {
        return Err(ServerOriginError::MissingHost);
    }
    if authority.contains('@') {
        return Err(ServerOriginError::CredentialsNotAllowed);
    }
    let (host, port_text) = if authority.starts_with('[') {
        let close = authority
            .find(']')
            .ok_or_else(|| ServerOriginError::InvalidHost(authority.to_owned()))?;
        // `]` is one byte, so `close + 1` is a char boundary.
        let (host, rest) = authority.split_at(close + 1);
        if rest.is_empty() {
            (host, None)
        } else if let Some(port) = rest.strip_prefix(':') {
            (host, Some(port))
        } else {
            return Err(ServerOriginError::InvalidHost(authority.to_owned()));
        }
    } else if let Some((host, port)) = authority.split_once(':') {
        (host, Some(port))
    } else {
        (authority, None)
    };
    Ok((host, parse_port(port_text)?))
}

fn parse_port(text: Option<&str>) -> Result<Option<u16>, ServerOriginError> {
    let Some(text) = text.filter(|text| !text.is_empty()) else {
        return Ok(None);
    };
    if text.len() > 5 || !text.bytes().all(|byte| byte.is_ascii_digit()) {
        return Err(ServerOriginError::InvalidPort(text.to_owned()));
    }
    text.parse::<u16>()
        .map(Some)
        .map_err(|_| ServerOriginError::InvalidPort(text.to_owned()))
}

fn normalized_host(raw: &str) -> Result<String, ServerOriginError> {
    if raw.is_empty() {
        return Err(ServerOriginError::MissingHost);
    }
    // Non-ASCII is rejected before case folding: Unicode lowercasing maps some non-ASCII scalars
    // (KELVIN SIGN) to ASCII letters.
    if !raw.is_ascii() {
        return Err(ServerOriginError::InvalidHost(raw.to_owned()));
    }
    let host = raw.to_ascii_lowercase();
    if host.starts_with('[') {
        let valid = host
            .strip_prefix('[')
            .and_then(|rest| rest.strip_suffix(']'))
            .is_some_and(|inner| {
                inner.contains(':')
                    && inner
                        .chars()
                        .all(|c| c.is_ascii_hexdigit() || c == ':' || c == '.')
            });
        return if valid {
            Ok(host)
        } else {
            Err(ServerOriginError::InvalidHost(raw.to_owned()))
        };
    }
    let host_characters = host
        .chars()
        .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, '-' | '.' | '_'));
    if !host_characters || host.starts_with('.') || host.contains("..") {
        return Err(ServerOriginError::InvalidHost(raw.to_owned()));
    }
    reject_ambiguous_numeric_host(&host, raw)?;
    Ok(host)
}

/// WHATWG URL reinterprets a host whose last label is numeric (`0x7f000001`, `2130706433`,
/// `1.2.3`) as an IPv4 address. Only canonical dotted quads are accepted so the host compared is
/// the host the network stack connects to.
fn reject_ambiguous_numeric_host(host: &str, raw: &str) -> Result<(), ServerOriginError> {
    let invalid = || ServerOriginError::InvalidHost(raw.to_owned());
    let labels: Vec<&str> = host.split('.').collect();
    let trimmed = match labels.split_last() {
        Some((&"", rest)) => rest,
        _ => labels.as_slice(),
    };
    let last = trimmed.last().ok_or_else(invalid)?;
    let last_is_numeric = last.bytes().all(|byte| byte.is_ascii_digit())
        || last
            .strip_prefix("0x")
            .is_some_and(|hex| hex.bytes().all(|byte| byte.is_ascii_hexdigit()));
    if !last_is_numeric {
        return Ok(());
    }
    let canonical_quad = trimmed.len() == 4
        && labels.len() == 4
        && trimmed.iter().all(|label| {
            !label.is_empty()
                && label.len() <= 3
                && label.bytes().all(|byte| byte.is_ascii_digit())
                && (*label == "0" || !label.starts_with('0'))
                && label.parse::<u16>().is_ok_and(|value| value <= 255)
        });
    if canonical_quad {
        Ok(())
    } else {
        Err(invalid())
    }
}

/// `scheme:[//authority]path[?query][#fragment]`, split without decoding or normalizing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct UrlParts<'a> {
    pub(crate) scheme: &'a str,
    pub(crate) authority: Option<&'a str>,
    pub(crate) path: &'a str,
    pub(crate) query: Option<&'a str>,
    pub(crate) fragment: Option<&'a str>,
}

impl<'a> UrlParts<'a> {
    /// `None` when `raw` has no RFC 3986 scheme.
    pub(crate) fn split(raw: &'a str) -> Option<Self> {
        let (scheme, rest) = raw.split_once(':')?;
        let mut scheme_chars = scheme.chars();
        let valid_scheme = scheme_chars.next().is_some_and(|c| c.is_ascii_alphabetic())
            && scheme_chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '-' | '.'));
        if !valid_scheme {
            return None;
        }
        let (before_fragment, fragment) = match rest.split_once('#') {
            Some((before, fragment)) => (before, Some(fragment)),
            None => (rest, None),
        };
        let (hierarchy, query) = match before_fragment.split_once('?') {
            Some((hierarchy, query)) => (hierarchy, Some(query)),
            None => (before_fragment, None),
        };
        let (authority, path) = hierarchy
            .strip_prefix("//")
            .map_or((None, hierarchy), |after| {
                let (authority, path) = after.split_at(after.find('/').unwrap_or(after.len()));
                (Some(authority), path)
            });
        Some(Self {
            scheme,
            authority,
            path,
            query,
            fragment,
        })
    }
}

// MARK: - Deep links

/// Which shell's deep-link rules to apply. See the module docs for the differences.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum DeepLinkPolicy {
    /// The macOS desktop app (and the Electron shell it replaces): home links, the CLI
    /// acknowledgment, and a minimal session-id check.
    #[default]
    Desktop,
    /// The iOS app: conversation links only, a stricter session-id denylist, and no
    /// acknowledgment.
    Ios,
}

/// Why a string is not an `omnigent://` link the app handles.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DeepLinkError {
    /// The scheme is missing or is not `omnigent`.
    UnsupportedScheme,
    /// There is no `//host` authority (`omnigent:` or `omnigent:///c/x`).
    MissingHost,
    /// The host or port is invalid.
    InvalidOrigin(ServerOriginError),
    /// The path is not one the policy routes. Carries the raw path.
    UnsupportedPath(String),
    /// The link contains whitespace or control characters.
    InvalidCharacters,
    /// `desktop_ack` is repeated or is not `<port>:<64 lowercase hex>`. Carries the value, or
    /// `"duplicate desktop_ack"`.
    InvalidAcknowledgment(String),
}

impl fmt::Display for DeepLinkError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnsupportedScheme => f.write_str("not an omnigent:// link"),
            Self::MissingHost => f.write_str("the link names no server"),
            Self::InvalidOrigin(error) => write!(f, "the link's server is invalid: {error}"),
            Self::UnsupportedPath(path) => write!(f, "unsupported deep link path '{path}'"),
            Self::InvalidCharacters => {
                f.write_str("the link contains whitespace or control characters")
            }
            Self::InvalidAcknowledgment(value) => {
                write!(f, "invalid {ACKNOWLEDGMENT_PARAMETER} '{value}'")
            }
        }
    }
}

impl std::error::Error for DeepLinkError {}

impl From<ServerOriginError> for DeepLinkError {
    fn from(error: ServerOriginError) -> Self {
        Self::InvalidOrigin(error)
    }
}

/// Where inside a server a deep link points.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum DeepLinkRoute {
    /// The server home, `omnigent://host` or `omnigent://host/`.
    Home,
    /// A conversation, `omnigent://host/c/<session_id>`. The id is percent-decoded.
    Conversation {
        /// The decoded session id.
        session_id: String,
    },
}

impl DeepLinkRoute {
    /// The basename-less SPA path, `/` or `/c/<id>`, with the id decoded (as the Swift shells
    /// expose it).
    #[must_use]
    pub fn path(&self) -> String {
        match self {
            Self::Home => "/".to_owned(),
            Self::Conversation { session_id } => format!("/c/{session_id}"),
        }
    }

    /// [`DeepLinkRoute::path`] with the id percent-encoded, safe to put in a URL path: no decoded
    /// `?`, `#`, `/` or `%` from the id can act as URL structure.
    #[must_use]
    pub fn encoded_path(&self) -> String {
        match self {
            Self::Home => "/".to_owned(),
            Self::Conversation { session_id } => format!("/c/{}", encode_segment(session_id)),
        }
    }
}

/// A one-time CLI handshake: `omnigent start --open-in-desktop` waits for
/// `POST http://127.0.0.1:<port>/desktop-open/<nonce>` before deciding not to open a browser.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct DeepLinkAcknowledgment {
    port: u16,
    nonce: String,
}

impl DeepLinkAcknowledgment {
    /// Validates `port` (1 to 65535) and `nonce` (64 lowercase hex characters).
    ///
    /// # Errors
    ///
    /// [`DeepLinkError::InvalidAcknowledgment`].
    pub fn new(port: u16, nonce: &str) -> Result<Self, DeepLinkError> {
        Self::parse_value(&format!("{port}:{nonce}"))
    }

    /// IPv4 loopback port the CLI listens on, 1 to 65535.
    #[must_use]
    pub const fn port(&self) -> u16 {
        self.port
    }

    /// 64 lowercase hex characters.
    #[must_use]
    pub fn nonce(&self) -> &str {
        &self.nonce
    }

    /// The path the desktop POSTs to on `127.0.0.1:<port>`. Always loopback, never a URL supplied
    /// by the link.
    #[must_use]
    pub fn callback_path(&self) -> String {
        format!("/desktop-open/{}", self.nonce)
    }

    fn parse_value(value: &str) -> Result<Self, DeepLinkError> {
        let invalid = || DeepLinkError::InvalidAcknowledgment(value.to_owned());
        let mut parts = value.split(':');
        let (Some(port_text), Some(nonce), None) = (parts.next(), parts.next(), parts.next())
        else {
            return Err(invalid());
        };
        let port_ok = (1..=5).contains(&port_text.len())
            && !port_text.starts_with('0')
            && port_text.bytes().all(|byte| byte.is_ascii_digit());
        let nonce_ok = nonce.len() == 64
            && nonce
                .bytes()
                .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte));
        if !port_ok || !nonce_ok {
            return Err(invalid());
        }
        let port = port_text.parse::<u16>().map_err(|_| invalid())?;
        Ok(Self {
            port,
            nonce: nonce.to_owned(),
        })
    }
}

/// Why a deep link could not be built.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DeepLinkBuildError {
    /// A link carries no scheme, so an origin whose scheme differs from the inferred one
    /// (`https://localhost`, `http://example.com`) cannot be expressed.
    SchemeNotInferable(ServerOrigin),
    /// The built link would not parse back to the same value under the policy (for example a
    /// home route under [`DeepLinkPolicy::Ios`], or a session id the policy rejects).
    NotRoundTrippable(DeepLinkError),
    /// The built link parsed to a different value.
    Mismatch,
}

impl fmt::Display for DeepLinkBuildError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::SchemeNotInferable(origin) => {
                write!(f, "a deep link cannot carry the scheme of {origin}")
            }
            Self::NotRoundTrippable(error) => write!(f, "the link would be rejected: {error}"),
            Self::Mismatch => f.write_str("the link would parse to a different destination"),
        }
    }
}

impl std::error::Error for DeepLinkBuildError {}

/// A parsed `omnigent://<host>[:port][/c/<session>]` link.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct OmnigentDeepLink {
    /// The server origin with its inferred scheme.
    pub origin: ServerOrigin,
    /// The in-app destination.
    pub route: DeepLinkRoute,
    /// The CLI handshake, when the link came from `omnigent start --open-in-desktop`. Always
    /// `None` under [`DeepLinkPolicy::Ios`].
    pub acknowledgment: Option<DeepLinkAcknowledgment>,
}

impl OmnigentDeepLink {
    /// Parses a link with [`DeepLinkPolicy::Desktop`]. Queries other than `desktop_ack`, and
    /// fragments, are ignored.
    ///
    /// # Errors
    ///
    /// The first problem found, checked in order: characters, scheme, host, origin, path,
    /// acknowledgment.
    pub fn parse(raw: &str) -> Result<Self, DeepLinkError> {
        Self::parse_with(raw, DeepLinkPolicy::Desktop)
    }

    /// Parses a link under `policy`.
    ///
    /// # Errors
    ///
    /// See [`OmnigentDeepLink::parse`].
    pub fn parse_with(raw: &str, policy: DeepLinkPolicy) -> Result<Self, DeepLinkError> {
        // Leading and trailing C0 controls and spaces are stripped, as the WHATWG parser does.
        let trimmed = raw.trim_matches(|c: char| c <= ' ');
        if !trimmed.chars().all(|c| c > ' ' && c != '\u{7F}') {
            return Err(DeepLinkError::InvalidCharacters);
        }
        let Some((scheme, after_scheme)) = trimmed.split_once(':') else {
            return Err(DeepLinkError::UnsupportedScheme);
        };
        if !scheme.eq_ignore_ascii_case(SCHEME) {
            return Err(DeepLinkError::UnsupportedScheme);
        }
        let after_slashes = after_scheme
            .strip_prefix("//")
            .ok_or(DeepLinkError::MissingHost)?;
        let authority_end = after_slashes
            .find(['/', '?', '#'])
            .unwrap_or(after_slashes.len());
        let (authority, rest) = after_slashes.split_at(authority_end);
        if authority.is_empty() {
            return Err(DeepLinkError::MissingHost);
        }
        let path_end = rest.find(['?', '#']).unwrap_or(rest.len());
        let (path, after_path) = rest.split_at(path_end);
        let query = after_path
            .strip_prefix('?')
            .map_or("", |query| query.split_once('#').map_or(query, |(q, _)| q));

        let (host, port) = split_authority(authority)?;
        let host = normalized_host(host)?;
        let origin = ServerOrigin::new(ServerOrigin::inferred_scheme(&host), &host, port)?;
        let route = route(path, policy)?;
        let acknowledgment = match policy {
            DeepLinkPolicy::Desktop => acknowledgment(query)?,
            DeepLinkPolicy::Ios => None,
        };
        Ok(Self {
            origin,
            route,
            acknowledgment,
        })
    }

    /// Builds the `omnigent://` link for this value, checking that it parses back unchanged
    /// under `policy`.
    ///
    /// # Errors
    ///
    /// [`DeepLinkBuildError`] when the link cannot express this value.
    pub fn to_link(&self, policy: DeepLinkPolicy) -> Result<String, DeepLinkBuildError> {
        if ServerOrigin::inferred_scheme(self.origin.host()) != self.origin.scheme() {
            return Err(DeepLinkBuildError::SchemeNotInferable(self.origin.clone()));
        }
        let mut link = format!(
            "{SCHEME}://{}{}",
            self.origin.authority(),
            self.route.encoded_path()
        );
        if let Some(acknowledgment) = &self.acknowledgment {
            link.push('?');
            link.push_str(ACKNOWLEDGMENT_PARAMETER);
            link.push('=');
            link.push_str(&acknowledgment.port.to_string());
            link.push(':');
            link.push_str(&acknowledgment.nonce);
        }
        let parsed =
            Self::parse_with(&link, policy).map_err(DeepLinkBuildError::NotRoundTrippable)?;
        if &parsed == self {
            Ok(link)
        } else {
            Err(DeepLinkBuildError::Mismatch)
        }
    }
}

/// `""` and `/` are home (desktop only); `/c/<id>` and `/c/<id>/` are a conversation.
fn route(path: &str, policy: DeepLinkPolicy) -> Result<DeepLinkRoute, DeepLinkError> {
    let unsupported = || DeepLinkError::UnsupportedPath(path.to_owned());
    if path.is_empty() || path == "/" {
        return match policy {
            DeepLinkPolicy::Desktop => Ok(DeepLinkRoute::Home),
            DeepLinkPolicy::Ios => Err(unsupported()),
        };
    }
    let mut segments: Vec<&str> = path.split('/').collect();
    if segments.last().is_some_and(|segment| segment.is_empty()) {
        segments.pop();
    }
    let ["", "c", encoded] = segments.as_slice() else {
        return Err(unsupported());
    };
    if encoded.is_empty() {
        return Err(unsupported());
    }
    let session_id = percent_decoded(encoded).ok_or_else(unsupported)?;
    // Both policies use one denylist: it rejects characters that smuggle URL structure (`?`, `#`,
    // `/`), enable traversal (`.`), or signal a malformed or residual escape (`%`), plus control
    // characters. The SPA stays the authority on what an id is.
    let valid = !session_id.is_empty()
        && session_id
            .chars()
            .all(|c| !matches!(c, '?' | '#' | '/' | '.' | '%') && c >= ' ' && c != '\u{7F}');
    if valid {
        Ok(DeepLinkRoute::Conversation { session_id })
    } else {
        Err(unsupported())
    }
}

fn acknowledgment(query: &str) -> Result<Option<DeepLinkAcknowledgment>, DeepLinkError> {
    let mut values: Vec<String> = Vec::new();
    for pair in query.split('&').filter(|pair| !pair.is_empty()) {
        let (name, value) = match pair.split_once('=') {
            Some((name, value)) => (name, Some(value)),
            None => (pair, None),
        };
        if form_decoded(name).as_deref() != Some(ACKNOWLEDGMENT_PARAMETER) {
            continue;
        }
        match value {
            None => values.push(String::new()),
            Some(encoded) => values.push(
                form_decoded(encoded)
                    .ok_or_else(|| DeepLinkError::InvalidAcknowledgment(encoded.to_owned()))?,
            ),
        }
    }
    match values.as_slice() {
        [] => Ok(None),
        [value] => DeepLinkAcknowledgment::parse_value(value).map(Some),
        _ => Err(DeepLinkError::InvalidAcknowledgment(format!(
            "duplicate {ACKNOWLEDGMENT_PARAMETER}"
        ))),
    }
}

/// `application/x-www-form-urlencoded` decoding, as `URLSearchParams` does.
fn form_decoded(text: &str) -> Option<String> {
    percent_decoded(&text.replace('+', " "))
}

/// Percent-decodes UTF-8. A stray `%` is kept literally (WHATWG); invalid UTF-8 returns `None`.
pub(crate) fn percent_decoded(text: &str) -> Option<String> {
    let mut bytes = Vec::with_capacity(text.len());
    let mut input = text.bytes();
    while let Some(byte) = input.next() {
        if byte == b'%' {
            let mut lookahead = input.clone();
            if let (Some(high), Some(low)) = (
                lookahead.next().and_then(hex_value),
                lookahead.next().and_then(hex_value),
            ) {
                bytes.push((high << 4) | low);
                input = lookahead;
                continue;
            }
        }
        bytes.push(byte);
    }
    String::from_utf8(bytes).ok()
}

const fn hex_value(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}

/// The upper-case hex digit for the low four bits of `value`.
fn hex_digit(value: u8) -> char {
    char::from(match value & 0x0F {
        digit @ 0..=9 => b'0' + digit,
        digit => b'A' + (digit - 10),
    })
}

/// Percent-encodes everything but RFC 3986 unreserved characters.
fn encode_segment(text: &str) -> String {
    let mut encoded = String::with_capacity(text.len());
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') {
            encoded.push(char::from(byte));
        } else {
            encoded.push('%');
            encoded.push(hex_digit(byte >> 4));
            encoded.push(hex_digit(byte));
        }
    }
    encoded
}

// MARK: - Conversation URL

/// Why a server URL cannot take a conversation route.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ConversationUrlError {
    /// The server URL has no hierarchical path (`mailto:`, `data:`).
    NotHierarchical(String),
}

impl fmt::Display for ConversationUrlError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotHierarchical(url) => write!(f, "'{url}' cannot hold a conversation path"),
        }
    }
}

impl std::error::Error for ConversationUrlError {}

/// The URL that opens `route` on a server, port of iOS `AppRootView.conversationURL`: the route is
/// appended under the server URL's mount, and the query (`?o=` workspace selector) and fragment
/// are kept.
///
/// # Errors
///
/// [`ConversationUrlError::NotHierarchical`] for a URL without a path.
pub fn conversation_url(
    server_url: &Url,
    route: &DeepLinkRoute,
) -> Result<Url, ConversationUrlError> {
    if server_url.cannot_be_a_base() {
        return Err(ConversationUrlError::NotHierarchical(
            server_url.as_str().to_owned(),
        ));
    }
    let mount = server_url.path().trim_end_matches('/');
    let path = format!("{mount}{}", route.encoded_path());
    let mut url = server_url.clone();
    url.set_path(&path);
    Ok(url)
}

#[cfg(test)]
mod tests {
    use super::*;

    const HEX: &str = "e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9";

    fn ios(raw: &str) -> Result<OmnigentDeepLink, DeepLinkError> {
        OmnigentDeepLink::parse_with(raw, DeepLinkPolicy::Ios)
    }

    fn desktop(raw: &str) -> Result<OmnigentDeepLink, DeepLinkError> {
        OmnigentDeepLink::parse(raw)
    }

    fn conv(id: &str) -> DeepLinkRoute {
        DeepLinkRoute::Conversation {
            session_id: id.into(),
        }
    }

    #[test]
    fn valid_links_normalize_origins_and_routes() {
        let hex_url = format!("omnigent://localhost:8000/c/{HEX}/");
        let hex_path = format!("/c/{HEX}");
        for (raw, origin, path) in [
            (hex_url.as_str(), "http://localhost:8000", hex_path.as_str()),
            (
                "omnigent://127.0.0.1:8000/c/e4f5a6b7-c8d9-e0f1-a2b3-c4d5e6f7a8b9",
                "http://127.0.0.1:8000",
                "/c/e4f5a6b7-c8d9-e0f1-a2b3-c4d5e6f7a8b9",
            ),
            (
                "omnigent://[::1]:8000/c/conv_abc",
                "http://[::1]:8000",
                "/c/conv_abc",
            ),
            (
                "omnigent://example.com:8443/c/ag_1",
                "https://example.com:8443",
                "/c/ag_1",
            ),
            (
                "  OMNIGENT://Example.COM:443/c/conv%5Fabc?q=1#f\n",
                "https://example.com",
                "/c/conv_abc",
            ),
            ("omnigent://[fe80::1]/c/x", "https://[fe80::1]", "/c/x"),
        ] {
            let link = desktop(raw).unwrap();
            assert_eq!(link.origin.serialized(), origin, "{raw}");
            assert_eq!(link.route.path(), path, "{raw}");
            assert!(ios(raw).is_ok(), "{raw}");
        }
        assert!(
            desktop("omnigent://[::1]:8000/c/x")
                .unwrap()
                .origin
                .is_loopback()
        );
        for raw in [
            "omnigent://localhost:80/",
            "omnigent://LOCALHOST:/",
            "omnigent://localhost",
        ] {
            assert_eq!(desktop(raw).unwrap().route, DeepLinkRoute::Home);
            assert!(matches!(ios(raw), Err(DeepLinkError::UnsupportedPath(_))));
        }
    }

    #[test]
    fn rejects_invalid_schemes_paths_and_origins() {
        use DeepLinkError as E;
        use ServerOriginError as O;
        for (raw, err) in [
            ("https://localhost:8000/c/x", E::UnsupportedScheme),
            ("1bad:omnigent", E::UnsupportedScheme),
            ("", E::UnsupportedScheme),
            ("omnigent://", E::MissingHost),
            ("omnigent:///c/x", E::MissingHost),
            ("omnigent:c/x", E::MissingHost),
            ("not a url", E::InvalidCharacters),
            ("omnigent://local host/c/x", E::InvalidCharacters),
        ] {
            assert_eq!(desktop(raw), Err(err), "{raw}");
        }
        let bad_paths = "/inbox /c/ /c// /c/a/b /c/id%3Fq=1 /c/id%23f /c/id%2Fx /c/.. /c/%2e%2e /c/id%00x /c/id%0Ax /c/id%zz /c/%FF";
        for p in bad_paths.split(' ') {
            assert!(
                matches!(
                    desktop(&format!("omnigent://localhost{p}")),
                    Err(E::UnsupportedPath(_))
                ),
                "{p}"
            );
        }
        for (h, err) in [
            ("u@evil.example", O::CredentialsNotAllowed),
            ("0x7f000001", O::InvalidHost("0x7f000001".into())),
            ("127.0.0.01", O::InvalidHost("127.0.0.01".into())),
            ("exa%6Dple.com", O::InvalidHost("exa%6Dple.com".into())),
            (
                "caf\u{E9}.example",
                O::InvalidHost("caf\u{E9}.example".into()),
            ),
            ("[::1", O::InvalidHost("[::1".into())),
            ("localhost:99999", O::InvalidPort("99999".into())),
            ("localhost:80a", O::InvalidPort("80a".into())),
        ] {
            let raw = format!("omnigent://{h}/c/x");
            assert_eq!(desktop(&raw), Err(E::InvalidOrigin(err.clone())), "{h}");
            assert_eq!(ios(&raw), Err(E::InvalidOrigin(err)), "{h}");
        }
    }

    #[test]
    fn desktop_acknowledgment_parsing_and_rejection() {
        use DeepLinkError as E;
        let tok = "a".repeat(64);
        let url = format!("omnigent://localhost/?desktop_ack=1234:{tok}");
        let ack = desktop(&url).unwrap().acknowledgment.unwrap();
        assert_eq!(ack, DeepLinkAcknowledgment::new(1234, &tok).unwrap());
        assert_eq!(ack.callback_path(), format!("/desktop-open/{tok}"));
        let enc = format!("omnigent://localhost/?desktop_ack=1234%3A{tok}");
        assert_eq!(
            desktop(&enc).unwrap().acknowledgment.map(|a| a.port()),
            Some(1234)
        );
        assert_eq!(
            ios("omnigent://localhost/c/x?desktop_ack=bad")
                .unwrap()
                .acknowledgment,
            None
        );
        for bad in [
            String::new(),
            format!("0:{tok}"),
            format!("65536:{tok}"),
            "123:bad".into(),
            format!("1234:{}", tok.to_uppercase()),
        ] {
            let raw = format!("omnigent://localhost/?desktop_ack={bad}");
            assert!(matches!(desktop(&raw), Err(E::InvalidAcknowledgment(_))));
        }
        let dup = format!("omnigent://localhost/?desktop_ack=123:{tok}&desktop_ack=123:{tok}");
        assert!(matches!(desktop(&dup), Err(E::InvalidAcknowledgment(_))));
        let bad_r = format!("omnigent://localhost/settings?desktop_ack=123:{tok}");
        assert!(matches!(desktop(&bad_r), Err(E::UnsupportedPath(_))));
    }

    #[test]
    fn building_round_trips_and_rejects_unrepresentable_links() {
        use DeepLinkBuildError as B;
        let tok = "a".repeat(64);
        let link = desktop(&format!(
            "omnigent://LOCALHOST:8000/c/a%20b?desktop_ack=9:{tok}"
        ))
        .unwrap();
        assert_eq!(
            desktop(&link.to_link(DeepLinkPolicy::Desktop).unwrap()).unwrap(),
            link
        );
        let home = desktop("omnigent://example.com:8443").unwrap();
        assert_eq!(
            home.to_link(DeepLinkPolicy::Desktop).unwrap(),
            "omnigent://example.com:8443/"
        );
        assert!(home.to_link(DeepLinkPolicy::Ios).is_err());
        let local = ServerOrigin::new(OriginScheme::Https, "localhost", None).unwrap();
        let bad_local = OmnigentDeepLink {
            origin: local,
            route: DeepLinkRoute::Home,
            acknowledgment: None,
        };
        assert!(matches!(
            bad_local.to_link(DeepLinkPolicy::Desktop),
            Err(B::SchemeNotInferable(_))
        ));
        let remote = ServerOrigin::new(OriginScheme::Https, "example.com", None).unwrap();
        for id in ["a/b", "a.b"] {
            let bad = OmnigentDeepLink {
                origin: remote.clone(),
                route: conv(id),
                acknowledgment: None,
            };
            assert!(bad.to_link(DeepLinkPolicy::Desktop).is_err());
        }
        let ack = DeepLinkAcknowledgment::new(1234, &tok).unwrap();
        let with_ack = OmnigentDeepLink {
            origin: remote,
            route: conv("abc"),
            acknowledgment: Some(ack),
        };
        assert_eq!(with_ack.to_link(DeepLinkPolicy::Ios), Err(B::Mismatch));
    }

    #[test]
    fn conversation_url_and_server_origin_grammar() {
        use ServerOriginError as O;
        let base = Url::parse("https://workspace.example.com/omnigent/?o=123#view").unwrap();
        assert_eq!(
            conversation_url(&base, &conv("abc")).unwrap().as_str(),
            "https://workspace.example.com/omnigent/c/abc?o=123#view"
        );
        let mount = Url::parse("https://h.example.com/m").unwrap();
        let enc = conversation_url(&mount, &conv("a?b#c/d%e f")).unwrap();
        assert_eq!(
            enc.as_str(),
            "https://h.example.com/m/c/a%3Fb%23c%2Fd%25e%20f"
        );
        assert!(enc.query().is_none() && enc.fragment().is_none());
        let mail = Url::parse("mailto:a@b.c").unwrap();
        assert!(matches!(
            conversation_url(&mail, &DeepLinkRoute::Home),
            Err(ConversationUrlError::NotHierarchical(_))
        ));

        let o = ServerOrigin::parse("HTTPS://Example.com:443/").unwrap();
        assert_eq!(
            (o.serialized().as_str(), o.authority().as_str()),
            ("https://example.com", "example.com")
        );
        let v6 = ServerOrigin::from_url_str("http://[::1]:6767/omnigent/?o=1").unwrap();
        assert_eq!(v6.serialized(), "http://[::1]:6767");
        assert!(ServerOrigin::parse("http://[::1]x").is_err());
        assert_eq!(
            ServerOrigin::from_url_str("https://u:p@example.com/"),
            Err(O::CredentialsNotAllowed)
        );
        assert_eq!(
            ServerOrigin::from_url_str("https:/path-only"),
            Err(O::MissingHost)
        );
        let host = |raw: &str| ServerOrigin::new(OriginScheme::Https, raw, None);
        assert_eq!(host("A-B_c.Example.").unwrap().host(), "a-b_c.example.");
        assert!(host("1.2.3.4").is_ok() && host("v1.0x1g").is_ok());
        for bad in "1.2.3.4. 256.1.1.1 0x .example.com a..b [] [::G] \u{212A}.example".split(' ') {
            assert!(host(bad).is_err(), "{bad}");
        }
        assert!(host("").is_err() && UrlParts::split("1http://example.com").is_none());
        assert_eq!(percent_decoded("%e2%82%ac"), Some("\u{20AC}".into()));
        assert_eq!(percent_decoded("%e2%82"), None);
        assert_eq!(form_decoded("a+b%2B"), Some("a b+".into()));
    }
}
