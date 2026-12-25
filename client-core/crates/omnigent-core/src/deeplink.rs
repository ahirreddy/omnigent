//! `omnigent://` deep links and the server-origin grammar they share with managed preferences.

use std::fmt;

use crate::macros::{pub_enums, pub_structs};
use url::Url;

/// The URL scheme the apps register for deep links.
pub const SCHEME: &str = "omnigent";

/// Query parameter carrying the CLI acknowledgment, `<port>:<64 lowercase hex>`.
pub const ACKNOWLEDGMENT_PARAMETER: &str = "desktop_ack";

/// Hosts that run on this machine. They default to `http`, everything else to `https`.
pub const LOOPBACK_HOSTS: [&str; 3] = ["localhost", "127.0.0.1", "[::1]"];

// MARK: - Server origin

pub_enums! {
    /// Why a scheme, host or port does not form a usable server origin.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum ServerOriginError {
        #[error("unsupported scheme '{0}'")] UnsupportedScheme(String) => "The scheme is not `http` or `https`.",
        #[error("missing host")] MissingHost => "The host is empty.",
        #[error("invalid host '{0}'")] InvalidHost(String) => "The host is not a valid DNS name, canonical IPv4 address, or bracketed IPv6 literal.",
        #[error("invalid port '{0}'")] InvalidPort(String) => "The port is not a decimal number from 0 to 65535.",
        #[error("credentials are not allowed")] CredentialsNotAllowed => "The origin includes a user name or password.",
    }
    /// An origin scheme.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
    pub enum OriginScheme {
        Http => "Plain HTTP, used for loopback servers.",
        Https => "TLS.",
    }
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
    /// # Errors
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
#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct ServerOrigin {
    scheme: OriginScheme,
    host: String,
    port: Option<u16>,
}

impl ServerOrigin {
    /// Validates and normalizes an origin.
    /// # Errors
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

    /// Parses a serialized origin such as `https://example.com:8443`, optionally with one trailing `/`.
    /// # Errors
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

    /// The origin of an absolute http(s) URL string.
    /// # Errors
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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct UrlParts<'a> {
    pub(crate) scheme: &'a str,
    pub(crate) authority: Option<&'a str>,
    pub(crate) path: &'a str,
    pub(crate) query: Option<&'a str>,
    pub(crate) fragment: Option<&'a str>,
}

impl<'a> UrlParts<'a> {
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

pub_enums! {
    /// Which shell's deep-link rules to apply. See the module docs for the differences.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum DeepLinkPolicy {
        #[default] Desktop => "The macOS desktop app (and the Electron shell it replaces): home links, the CLI acknowledgment, and a minimal session-id check.",
        Ios => "The iOS app: conversation links only, a stricter session-id denylist, and no acknowledgment.",
    }
    /// Why a string is not an `omnigent://` link the app handles.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum DeepLinkError {
        #[error("not an omnigent:// link")] UnsupportedScheme => "The scheme is missing or is not `omnigent`.",
        #[error("the link names no server")] MissingHost => "There is no `//host` authority (`omnigent:` or `omnigent:///c/x`).",
        #[error("the link's server is invalid: {0}")] InvalidOrigin(ServerOriginError) => "The host or port is invalid.",
        #[error("unsupported deep link path '{0}'")] UnsupportedPath(String) => "The path is not one the policy routes.",
        #[error("the link contains whitespace or control characters")] InvalidCharacters => "The link contains whitespace or control characters.",
        #[error("invalid {ACKNOWLEDGMENT_PARAMETER} '{0}'")] InvalidAcknowledgment(String) => "`desktop_ack` is repeated or is not `<port>:<64 lowercase hex>`.",
    }
}

impl From<ServerOriginError> for DeepLinkError {
    fn from(error: ServerOriginError) -> Self {
        Self::InvalidOrigin(error)
    }
}

pub_enums! {
    /// Where inside a server a deep link points.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum DeepLinkRoute {
        Home => "The server home, `omnigent://host` or `omnigent://host/`.",
        Conversation { session_id: String => "The decoded session id." } => "A conversation, `omnigent://host/c/<session_id>`. The id is percent-decoded.",
    }
}

impl DeepLinkRoute {
    /// The basename-less SPA path, `/` or `/c/<id>`, with the id decoded (as the Swift shells expose it).
    #[must_use]
    pub fn path(&self) -> String {
        match self {
            Self::Home => "/".to_owned(),
            Self::Conversation { session_id } => format!("/c/{session_id}"),
        }
    }

    /// [`DeepLinkRoute::path`] with the id percent-encoded, safe to put in a URL path: no decoded `?`, `#`, `/` or `%` from the id can act as URL structure.
    #[must_use]
    pub fn encoded_path(&self) -> String {
        match self {
            Self::Home => "/".to_owned(),
            Self::Conversation { session_id } => format!("/c/{}", encode_segment(session_id)),
        }
    }
}

/// A one-time CLI handshake: `omnigent start --open-in-desktop` waits for `POST http://127.0.0.1:<port>/desktop-open/<nonce>` before deciding not to open a browser.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct DeepLinkAcknowledgment {
    port: u16,
    nonce: String,
}

impl DeepLinkAcknowledgment {
    /// Validates `port` (1 to 65535) and `nonce` (64 lowercase hex characters).
    /// # Errors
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

    /// The path the desktop POSTs to on `127.0.0.1:<port>`.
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

pub_enums! {
    /// Why a deep link could not be built.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum DeepLinkBuildError {
        #[error("a deep link cannot carry the scheme of {0}")] SchemeNotInferable(ServerOrigin) => "An origin whose scheme differs from the inferred one cannot be expressed.",
        #[error("the link would be rejected: {0}")] NotRoundTrippable(DeepLinkError) => "The built link would not parse back under the policy.",
        #[error("the link would parse to a different destination")] Mismatch => "The built link parsed to a different value.",
    }
}

pub_structs! {
    /// A parsed `omnigent://<host>[:port][/c/<session>]` link.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    pub struct OmnigentDeepLink {
        pub origin: ServerOrigin => "The server origin with its inferred scheme.",
        pub route: DeepLinkRoute => "The in-app destination.",
        pub acknowledgment: Option<DeepLinkAcknowledgment> => "The CLI handshake, when the link came from `omnigent start --open-in-desktop`.",
    }
}

impl OmnigentDeepLink {
    /// Parses a link with [`DeepLinkPolicy::Desktop`].
    /// # Errors
    /// The first problem found, checked in order: characters, scheme, host, origin, path, acknowledgment.
    pub fn parse(raw: &str) -> Result<Self, DeepLinkError> {
        Self::parse_with(raw, DeepLinkPolicy::Desktop)
    }

    /// Parses a link under `policy`.
    /// # Errors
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

    /// Builds the `omnigent://` link for this value, checking that it parses back unchanged under `policy`.
    /// # Errors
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

fn form_decoded(text: &str) -> Option<String> {
    percent_decoded(&text.replace('+', " "))
}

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

pub(crate) const fn hex_value(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}

fn hex_digit(value: u8) -> char {
    char::from(match value & 0x0F {
        digit @ 0..=9 => b'0' + digit,
        digit => b'A' + (digit - 10),
    })
}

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
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ConversationUrlError {
    /// The server URL has no hierarchical path (`mailto:`, `data:`).
    #[error("'{0}' cannot hold a conversation path")]
    NotHierarchical(String),
}

/// The URL that opens `route` on a server, port of iOS `AppRootView.conversationURL`: the route is appended under the server URL's mount, and the query (`?o=` workspace selector) and fragment are kept.
/// # Errors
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

    fn ios(raw: &str) -> Result<OmnigentDeepLink, DeepLinkError> {
        OmnigentDeepLink::parse_with(raw, DeepLinkPolicy::Ios)
    }

    fn conv(id: &str) -> DeepLinkRoute {
        DeepLinkRoute::Conversation {
            session_id: id.into(),
        }
    }

    #[test]
    fn parses_valid_and_rejects_invalid_links() {
        for (raw, origin, path) in [
            (
                "omnigent://localhost:8000/c/abc/",
                "http://localhost:8000",
                "/c/abc",
            ),
            (
                "omnigent://[::1]:8000/c/conv_abc",
                "http://[::1]:8000",
                "/c/conv_abc",
            ),
            (
                "  OMNIGENT://Example.COM:443/c/conv%5Fabc?q=1#f\n",
                "https://example.com",
                "/c/conv_abc",
            ),
        ] {
            let link = OmnigentDeepLink::parse(raw).unwrap();
            assert_eq!(
                (
                    link.origin.serialized().as_str(),
                    link.route.path().as_str()
                ),
                (origin, path)
            );
            assert!(ios(raw).is_ok());
        }
        assert_eq!(
            OmnigentDeepLink::parse("omnigent://localhost")
                .unwrap()
                .route,
            DeepLinkRoute::Home
        );
        assert!(matches!(
            ios("omnigent://localhost"),
            Err(DeepLinkError::UnsupportedPath(_))
        ));
        for bad in [
            "https://localhost/c/x",
            "omnigent://",
            "not a url",
            "omnigent://localhost/c/.. ",
            "omnigent://localhost/c/id%2Fx",
            "omnigent://u@evil.example/c/x",
            "omnigent://0x7f000001/c/x",
            "omnigent://localhost:99999/c/x",
        ] {
            assert!(OmnigentDeepLink::parse(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn ack_round_trip_and_conversation_url() {
        let tok = "a".repeat(64);
        let u = format!("omnigent://LOCALHOST:8000/c/a%20b?desktop_ack=9:{tok}");
        let link = OmnigentDeepLink::parse(&u).unwrap();
        assert_eq!(
            link.acknowledgment
                .as_ref()
                .map(DeepLinkAcknowledgment::callback_path),
            Some(format!("/desktop-open/{tok}"))
        );
        assert_eq!(
            OmnigentDeepLink::parse(&link.to_link(DeepLinkPolicy::Desktop).unwrap()).unwrap(),
            link
        );
        assert!(
            OmnigentDeepLink::parse(&format!("omnigent://localhost/?desktop_ack=0:{tok}")).is_err()
        );
        assert!(
            OmnigentDeepLink::parse(&format!(
                "omnigent://localhost/?desktop_ack=1:{tok}&desktop_ack=1:{tok}"
            ))
            .is_err()
        );

        let base = Url::parse("https://h.example.com/m?o=1#f").unwrap();
        assert_eq!(
            conversation_url(&base, &conv("a?b#c/d%e f"))
                .unwrap()
                .as_str(),
            "https://h.example.com/m/c/a%3Fb%23c%2Fd%25e%20f?o=1#f"
        );
        assert!(
            conversation_url(&Url::parse("mailto:a@b.c").unwrap(), &DeepLinkRoute::Home).is_err()
        );
        assert_eq!(percent_decoded("%e2%82%ac"), Some("\u{20AC}".into()));
        assert_eq!(percent_decoded("%e2%82"), None);
    }
}
