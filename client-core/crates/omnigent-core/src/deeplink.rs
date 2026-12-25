//! `omnigent://` deep links and the server-origin grammar they share with managed preferences.

use std::fmt;

use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs};
use url::Url;

pub_consts! {
    pub const SCHEME: &str = "omnigent" => "The URL scheme the apps register for deep links.";
    pub const ACKNOWLEDGMENT_PARAMETER: &str = "desktop_ack" => "Query parameter carrying the CLI acknowledgment, `<port>:<64 lowercase hex>`.";
    pub const LOOPBACK_HOSTS: [&str; 3] = ["localhost", "127.0.0.1", "[::1]"] => "Hosts that run on this machine. They default to `http`, everything else to `https`.";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum ServerOriginError {
        #[error("unsupported scheme '{0}'")] UnsupportedScheme(String),
        #[error("missing host")] MissingHost,
        #[error("invalid host '{0}'")] InvalidHost(String),
        #[error("invalid port '{0}'")] InvalidPort(String),
        #[error("credentials are not allowed")] CredentialsNotAllowed,
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)] pub enum OriginScheme { Http, Https }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum DeepLinkPolicy { #[default] Desktop, Ios }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum DeepLinkError {
        #[error("not an omnigent:// link")] UnsupportedScheme,
        #[error("the link names no server")] MissingHost,
        #[error("the link's server is invalid: {0}")] InvalidOrigin(#[from] ServerOriginError),
        #[error("unsupported deep link path '{0}'")] UnsupportedPath(String),
        #[error("the link contains whitespace or control characters")] InvalidCharacters,
        #[error("invalid {ACKNOWLEDGMENT_PARAMETER} '{0}'")] InvalidAcknowledgment(String),
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum DeepLinkRoute { Home, Conversation { session_id: String } }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum DeepLinkBuildError {
        #[error("a deep link cannot carry the scheme of {0}")] SchemeNotInferable(ServerOrigin),
        #[error("the link would be rejected: {0}")] NotRoundTrippable(DeepLinkError),
        #[error("the link would parse to a different destination")] Mismatch,
    }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum ConversationUrlError {
        #[error("'{0}' cannot hold a conversation path")] NotHierarchical(String),
    }
}

pub_structs! {
    /// An http(s) origin: scheme, lowercased host and non-default port, as in WHATWG `URL.origin`.
    #[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)] pub struct ServerOrigin { scheme: OriginScheme, host: String, port: Option<u16> }
    /// A one-time CLI handshake: `omnigent start --open-in-desktop` waits for `POST http://127.0.0.1:<port>/desktop-open/<nonce>` before deciding not to open a browser.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct DeepLinkAcknowledgment { port: u16, nonce: String }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct OmnigentDeepLink { pub origin: ServerOrigin, pub route: DeepLinkRoute, pub acknowledgment: Option<DeepLinkAcknowledgment> }
}

impl OriginScheme {
    methods! {
        #[must_use] pub const fn as_str(self) -> &'static str => "`\"http\"` or `\"https\"`." { lut! { self; Self::Http => "http"; Self::Https => "https"; } }
        #[must_use] pub const fn default_port(self) -> u16 => "The port omitted from a serialized origin." { lut! { self; Self::Http => 80; Self::Https => 443; } }
        pub fn parse(raw: &str) -> Result<Self, ServerOriginError> => "Parses a scheme case-insensitively.\n# Errors\n[`ServerOriginError::UnsupportedScheme`] for anything but http and https." {
            let lowered = raw.to_lowercase();
            lut! { lowered.as_str(); "http" => Ok(Self::Http); "https" => Ok(Self::Https); _ => Err(ServerOriginError::UnsupportedScheme(lowered)); }
        }
    }
}

impl ServerOrigin {
    methods! {
        pub fn new(scheme: OriginScheme, host: &str, port: Option<u16>) -> Result<Self, ServerOriginError> => "Validates and normalizes an origin.\n# Errors\n[`ServerOriginError`] when the host is invalid." {
            Ok(Self { scheme, host: normalized_host(host)?, port: port.filter(|p| *p != scheme.default_port()) })
        }
        pub fn parse(serialized: &str) -> Result<Self, ServerOriginError> => "Parses a serialized origin such as `https://example.com:8443`, optionally with one trailing `/`.\n# Errors\n[`ServerOriginError`] when it is not a bare http(s) origin." {
            let Some((raw_scheme, authority)) = serialized.split_once("://") else { return Err(ServerOriginError::UnsupportedScheme(serialized.to_owned())); };
            let (host, port) = split_authority(authority.strip_suffix('/').unwrap_or(authority))?;
            Self::new(OriginScheme::parse(raw_scheme)?, host, port)
        }
        pub fn from_url_str(raw: &str) -> Result<Self, ServerOriginError> => "The origin of an absolute http(s) URL string.\n# Errors\n[`ServerOriginError`] for other schemes, credentials or an invalid host or port." {
            let parts = UrlParts::split(raw).ok_or_else(|| ServerOriginError::UnsupportedScheme(String::new()))?;
            let scheme = OriginScheme::parse(parts.scheme)?;
            let authority = parts.authority.ok_or(ServerOriginError::MissingHost)?;
            if authority.contains('@') { return Err(ServerOriginError::CredentialsNotAllowed); }
            let (host, port) = split_authority(authority)?;
            Self::new(scheme, host, port)
        }
        #[must_use] pub fn inferred_scheme(normalized_host: &str) -> OriginScheme => "The scheme the link-style `host[:port]` gets: `http` for loopback, otherwise `https`." {
            choose! { LOOPBACK_HOSTS.contains(&normalized_host) => OriginScheme::Http; OriginScheme::Https }
        }
        #[must_use] pub const fn scheme(&self) -> OriginScheme => "The scheme." { self.scheme }
        #[must_use] pub fn host(&self) -> &str => "Lowercased host; IPv6 literals keep their brackets, for example `[::1]`." { &self.host }
        #[must_use] pub const fn port(&self) -> Option<u16> => "Explicit port, or `None` when it is the scheme's default." { self.port }
        #[must_use] pub fn is_loopback(&self) -> bool => "Whether the host is this machine." { LOOPBACK_HOSTS.contains(&self.host.as_str()) }
        #[must_use] pub fn authority(&self) -> String => "`host[:port]`, the form a deep link carries and a server label shows." { self.port.map_or_else(|| self.host.clone(), |p| format!("{}:{p}", self.host)) }
        #[must_use] pub fn serialized(&self) -> String => "`scheme://host[:port]` with no trailing slash, matching WHATWG `URL.origin`." { format!("{}://{}", self.scheme.as_str(), self.authority()) }
    }
}

impl fmt::Display for ServerOrigin {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.serialized())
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
    methods! {
        pub(crate) fn split(raw: &'a str) -> Option<Self> {
            let (scheme, rest) = raw.split_once(':')?;
            let mut chars = scheme.chars();
            if !(chars.next().is_some_and(|c| c.is_ascii_alphabetic()) && chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '-' | '.'))) { return None; }
            let (before_frag, fragment) = rest.split_once('#').map_or((rest, None), |(b, f)| (b, Some(f)));
            let (hierarchy, query) = before_frag.split_once('?').map_or((before_frag, None), |(h, q)| (h, Some(q)));
            let (authority, path) = hierarchy.strip_prefix("//").map_or((None, hierarchy), |after| {
                let (a, p) = after.split_at(after.find('/').unwrap_or(after.len()));
                (Some(a), p)
            });
            Some(build! { Self { scheme, authority, path, query, fragment } })
        }
    }
}

impl DeepLinkRoute {
    methods! {
        #[must_use] pub fn path(&self) -> String => "The basename-less SPA path, `/` or `/c/<id>`, with the id decoded." {
            lut! { self; Self::Home => "/".to_owned(); Self::Conversation { session_id } => format!("/c/{session_id}"); }
        }
        #[must_use] pub fn encoded_path(&self) -> String => "[`DeepLinkRoute::path`] with the id percent-encoded, safe to put in a URL path." {
            lut! { self; Self::Home => "/".to_owned(); Self::Conversation { session_id } => format!("/c/{}", encode_segment(session_id)); }
        }
    }
}

impl DeepLinkAcknowledgment {
    methods! {
        pub fn new(port: u16, nonce: &str) -> Result<Self, DeepLinkError> => "Validates `port` (1 to 65535) and `nonce` (64 lowercase hex characters).\n# Errors\n[`DeepLinkError::InvalidAcknowledgment`]." { Self::parse_value(&format!("{port}:{nonce}")) }
        #[must_use] pub const fn port(&self) -> u16 => "IPv4 loopback port the CLI listens on, 1 to 65535." { self.port }
        #[must_use] pub fn nonce(&self) -> &str => "64 lowercase hex characters." { &self.nonce }
        #[must_use] pub fn callback_path(&self) -> String => "The path the desktop POSTs to on `127.0.0.1:<port>`." { format!("/desktop-open/{}", self.nonce) }
        fn parse_value(value: &str) -> Result<Self, DeepLinkError> {
            let invalid = || DeepLinkError::InvalidAcknowledgment(value.to_owned());
            let mut parts = value.split(':');
            let (Some(pt), Some(nonce), None) = (parts.next(), parts.next(), parts.next()) else { return Err(invalid()); };
            let port_ok = (1..=5).contains(&pt.len()) && !pt.starts_with('0') && pt.bytes().all(|b| b.is_ascii_digit());
            let nonce_ok = nonce.len() == 64 && nonce.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b));
            if !port_ok || !nonce_ok { return Err(invalid()); }
            Ok(Self { port: pt.parse::<u16>().map_err(|_| invalid())?, nonce: nonce.to_owned() })
        }
    }
}

impl OmnigentDeepLink {
    methods! {
        pub fn parse(raw: &str) -> Result<Self, DeepLinkError> => "Parses a link with [`DeepLinkPolicy::Desktop`].\n# Errors\nThe first problem found: characters, scheme, host, origin, path, acknowledgment." { Self::parse_with(raw, DeepLinkPolicy::Desktop) }
        pub fn parse_with(raw: &str, policy: DeepLinkPolicy) -> Result<Self, DeepLinkError> => "Parses a link under `policy`.\n# Errors\nSee [`OmnigentDeepLink::parse`]." {
            let trimmed = raw.trim_matches(|c: char| c <= ' ');
            if !trimmed.chars().all(|c| c > ' ' && c != '\u{7F}') { return Err(DeepLinkError::InvalidCharacters); }
            let Some((scheme, after_scheme)) = trimmed.split_once(':') else { return Err(DeepLinkError::UnsupportedScheme); };
            if !scheme.eq_ignore_ascii_case(SCHEME) { return Err(DeepLinkError::UnsupportedScheme); }
            let after_slashes = after_scheme.strip_prefix("//").ok_or(DeepLinkError::MissingHost)?;
            let (authority, rest) = after_slashes.split_at(after_slashes.find(['/', '?', '#']).unwrap_or(after_slashes.len()));
            if authority.is_empty() { return Err(DeepLinkError::MissingHost); }
            let (path, after_path) = rest.split_at(rest.find(['?', '#']).unwrap_or(rest.len()));
            let query = after_path.strip_prefix('?').map_or("", |q| q.split_once('#').map_or(q, |(q, _)| q));
            let (host, port) = split_authority(authority)?;
            let host = normalized_host(host)?;
            let origin = ServerOrigin::new(ServerOrigin::inferred_scheme(&host), &host, port)?;
            let route = route(path, policy)?;
            let acknowledgment = lut! { policy; DeepLinkPolicy::Desktop => acknowledgment(query)?; DeepLinkPolicy::Ios => None; };
            Ok(Self { origin, route, acknowledgment })
        }
        pub fn to_link(&self, policy: DeepLinkPolicy) -> Result<String, DeepLinkBuildError> => "Builds the `omnigent://` link for this value, checking that it parses back unchanged under `policy`.\n# Errors\n[`DeepLinkBuildError`] when the link cannot express this value." {
            if ServerOrigin::inferred_scheme(self.origin.host()) != self.origin.scheme() { return Err(DeepLinkBuildError::SchemeNotInferable(self.origin.clone())); }
            let query = self.acknowledgment.as_ref().map_or_else(String::new, |ack| format!("?{ACKNOWLEDGMENT_PARAMETER}={}:{}", ack.port, ack.nonce));
            let link = format!("{SCHEME}://{}{}{query}", self.origin.authority(), self.route.encoded_path());
            let parsed = Self::parse_with(&link, policy).map_err(DeepLinkBuildError::NotRoundTrippable)?;
            choose! { &parsed == self => Ok(link); Err(DeepLinkBuildError::Mismatch) }
        }
    }
}

methods! {
    pub(crate) fn split_authority(authority: &str) -> Result<(&str, Option<u16>), ServerOriginError> {
        if authority.is_empty() { return Err(ServerOriginError::MissingHost); }
        if authority.contains('@') { return Err(ServerOriginError::CredentialsNotAllowed); }
        let (host, port_text) = if authority.starts_with('[') {
            let close = authority.find(']').ok_or_else(|| ServerOriginError::InvalidHost(authority.to_owned()))?;
            let (host, rest) = authority.split_at(close + 1);
            if rest.is_empty() { (host, None) }
            else if let Some(port) = rest.strip_prefix(':') { (host, Some(port)) }
            else { return Err(ServerOriginError::InvalidHost(authority.to_owned())); }
        } else if let Some((host, port)) = authority.split_once(':') { (host, Some(port)) } else { (authority, None) };
        Ok((host, parse_port(port_text)?))
    }
    fn parse_port(text: Option<&str>) -> Result<Option<u16>, ServerOriginError> {
        let Some(text) = text.filter(|t| !t.is_empty()) else { return Ok(None); };
        if text.len() > 5 || !text.bytes().all(|b| b.is_ascii_digit()) { return Err(ServerOriginError::InvalidPort(text.to_owned())); }
        text.parse::<u16>().map(Some).map_err(|_| ServerOriginError::InvalidPort(text.to_owned()))
    }
    fn normalized_host(raw: &str) -> Result<String, ServerOriginError> {
        if raw.is_empty() { return Err(ServerOriginError::MissingHost); }
        if !raw.is_ascii() { return Err(ServerOriginError::InvalidHost(raw.to_owned())); }
        let host = raw.to_ascii_lowercase();
        if host.starts_with('[') {
            let valid = host.strip_prefix('[').and_then(|r| r.strip_suffix(']'))
                .is_some_and(|i| i.contains(':') && i.chars().all(|c| c.is_ascii_hexdigit() || c == ':' || c == '.'));
            return choose! { valid => Ok(host); Err(ServerOriginError::InvalidHost(raw.to_owned())) };
        }
        let ok = host.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, '-' | '.' | '_'));
        if !ok || host.starts_with('.') || host.contains("..") { return Err(ServerOriginError::InvalidHost(raw.to_owned())); }
        reject_ambiguous_numeric_host(&host, raw)?;
        Ok(host)
    }
    fn reject_ambiguous_numeric_host(host: &str, raw: &str) -> Result<(), ServerOriginError> {
        let invalid = || ServerOriginError::InvalidHost(raw.to_owned());
        let labels: Vec<&str> = host.split('.').collect();
        let trimmed = match labels.split_last() { Some((&"", rest)) => rest, _ => labels.as_slice() };
        let last = trimmed.last().ok_or_else(invalid)?;
        let numeric = last.bytes().all(|b| b.is_ascii_digit()) || last.strip_prefix("0x").is_some_and(|h| h.bytes().all(|b| b.is_ascii_hexdigit()));
        if !numeric { return Ok(()); }
        let quad = trimmed.len() == 4 && labels.len() == 4 && trimmed.iter().all(|l| {
            !l.is_empty() && l.len() <= 3 && l.bytes().all(|b| b.is_ascii_digit()) && (*l == "0" || !l.starts_with('0')) && l.parse::<u16>().is_ok_and(|v| v <= 255)
        });
        choose! { quad => Ok(()); Err(invalid()) }
    }
    fn route(path: &str, policy: DeepLinkPolicy) -> Result<DeepLinkRoute, DeepLinkError> {
        let unsupported = || DeepLinkError::UnsupportedPath(path.to_owned());
        if path.is_empty() || path == "/" {
            return lut! { policy; DeepLinkPolicy::Desktop => Ok(DeepLinkRoute::Home); DeepLinkPolicy::Ios => Err(unsupported()); };
        }
        let mut segments: Vec<&str> = path.split('/').collect();
        if segments.last().is_some_and(|s| s.is_empty()) { segments.pop(); }
        let ["", "c", encoded] = segments.as_slice() else { return Err(unsupported()); };
        if encoded.is_empty() { return Err(unsupported()); }
        let session_id = percent_decoded(encoded).ok_or_else(unsupported)?;
        let valid = !session_id.is_empty() && session_id.chars().all(|c| !matches!(c, '?' | '#' | '/' | '.' | '%') && c >= ' ' && c != '\u{7F}');
        choose! { valid => Ok(DeepLinkRoute::Conversation { session_id }); Err(unsupported()) }
    }
    fn acknowledgment(query: &str) -> Result<Option<DeepLinkAcknowledgment>, DeepLinkError> {
        let mut values: Vec<String> = Vec::new();
        for pair in query.split('&').filter(|p| !p.is_empty()) {
            let (name, value) = pair.split_once('=').map_or((pair, None), |(n, v)| (n, Some(v)));
            if form_decoded(name).as_deref() != Some(ACKNOWLEDGMENT_PARAMETER) { continue; }
            values.push(match value {
                None => String::new(),
                Some(enc) => form_decoded(enc).ok_or_else(|| DeepLinkError::InvalidAcknowledgment(enc.to_owned()))?,
            });
        }
        match values.as_slice() {
            [] => Ok(None),
            [value] => DeepLinkAcknowledgment::parse_value(value).map(Some),
            _ => Err(DeepLinkError::InvalidAcknowledgment(format!("duplicate {ACKNOWLEDGMENT_PARAMETER}"))),
        }
    }
    fn form_decoded(text: &str) -> Option<String> { percent_decoded(&text.replace('+', " ")) }
    pub(crate) fn percent_decoded(text: &str) -> Option<String> {
        let (mut bytes, mut input) = (Vec::with_capacity(text.len()), text.bytes());
        while let Some(byte) = input.next() {
            if byte == b'%' {
                let mut lookahead = input.clone();
                if let (Some(high), Some(low)) = (lookahead.next().and_then(hex_value), lookahead.next().and_then(hex_value)) {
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
        lut! { byte; b'0'..=b'9' => Some(byte - b'0'); b'a'..=b'f' => Some(byte - b'a' + 10); b'A'..=b'F' => Some(byte - b'A' + 10); _ => None; }
    }
    fn hex_digit(value: u8) -> char { char::from(lut! { value & 0x0F; d @ 0..=9 => b'0' + d; d => b'A' + (d - 10); }) }
    fn encode_segment(text: &str) -> String {
        let mut out = String::with_capacity(text.len());
        for b in text.bytes() {
            if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') { out.push(char::from(b)); }
            else { out.push('%'); out.push(hex_digit(b >> 4)); out.push(hex_digit(b)); }
        }
        out
    }
    pub fn conversation_url(server_url: &Url, route: &DeepLinkRoute) -> Result<Url, ConversationUrlError> => "The URL that opens `route` on a server.\n# Errors\n[`ConversationUrlError::NotHierarchical`] for a URL without a path." {
        if server_url.cannot_be_a_base() { return Err(ConversationUrlError::NotHierarchical(server_url.as_str().to_owned())); }
        let mut url = server_url.clone();
        url.set_path(&format!("{}{}", server_url.path().trim_end_matches('/'), route.encoded_path()));
        Ok(url)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, chk, eqs, for_cases};
    methods! {
        fn ios(raw: &str) -> Result<OmnigentDeepLink, DeepLinkError> { OmnigentDeepLink::parse_with(raw, DeepLinkPolicy::Ios) }
        #[test] fn parses_valid_rejects_invalid_and_builds_urls() {
            for_cases! { (raw, origin, path) in {
                ("omnigent://localhost:8000/c/abc/", "http://localhost:8000", "/c/abc");
                ("omnigent://[::1]:8000/c/conv_abc", "http://[::1]:8000", "/c/conv_abc");
                ("  OMNIGENT://Example.COM:443/c/conv%5Fabc?q=1#f\n", "https://example.com", "/c/conv_abc");
            } {
                let link = OmnigentDeepLink::parse(raw).unwrap();
                assert_eq!((link.origin.serialized().as_str(), link.route.path().as_str()), (origin, path));
                assert!(ios(raw).is_ok());
            }}
            for_cases! { bad in {
                "https://localhost/c/x"; "omnigent://"; "not a url"; "omnigent://localhost/c/.. ";
                "omnigent://localhost/c/id%2Fx"; "omnigent://u@evil.example/c/x";
                "omnigent://0x7f000001/c/x"; "omnigent://localhost:99999/c/x";
            } { assert!(OmnigentDeepLink::parse(bad).is_err(), "{bad}"); }}
            let tok = "a".repeat(64);
            let link = OmnigentDeepLink::parse(&format!("omnigent://LOCALHOST:8000/c/a%20b?desktop_ack=9:{tok}")).unwrap();
            let base = Url::parse("https://h.example.com/m?o=1#f").unwrap();
            let conv = DeepLinkRoute::Conversation { session_id: "a?b#c/d%e f".into() };
            chk! { ios("omnigent://localhost") => Err(DeepLinkError::UnsupportedPath(_)); }
            asserts! {
                OmnigentDeepLink::parse(&format!("omnigent://localhost/?desktop_ack=0:{tok}")).is_err();
                OmnigentDeepLink::parse(&format!("omnigent://localhost/?desktop_ack=1:{tok}&desktop_ack=1:{tok}")).is_err();
                conversation_url(&Url::parse("mailto:a@b.c").unwrap(), &DeepLinkRoute::Home).is_err();
            }
            eqs! {
                OmnigentDeepLink::parse("omnigent://localhost").unwrap().route => DeepLinkRoute::Home;
                link.acknowledgment.as_ref().map(DeepLinkAcknowledgment::callback_path) => Some(format!("/desktop-open/{tok}"));
                OmnigentDeepLink::parse(&link.to_link(DeepLinkPolicy::Desktop).unwrap()).unwrap() => link;
                conversation_url(&base, &conv).unwrap().as_str() => "https://h.example.com/m/c/a%3Fb%23c%2Fd%25e%20f?o=1#f";
                percent_decoded("%e2%82%ac") => Some("\u{20AC}".into());
                percent_decoded("%e2%82") => None;
            }
        }
    }
}
