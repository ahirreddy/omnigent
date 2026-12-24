//! `GET /.well-known/omnigent.json` (see `well_known_manifest` in `omnigent/server/app.py`).
//!
//! Decoding follows the server contract: unknown fields are ignored, and optional fields with the
//! wrong JSON type read as absent, like the Swift parser in `web/ios/Omnigent/ServerManifest.swift`.
//! Only `manifest_version` is required. Gate on `manifest_version >= N`, never `== N`.

use std::fmt;

use serde::de::{self, DeserializeOwned, Deserializer};
use serde::{Deserialize, Serialize, Serializer};
use serde_json::Value;

/// Fixed path at the server's origin; a mount path is not prepended.
pub const MANIFEST_PATH: &str = "/.well-known/omnigent.json";

const SESSION_COOKIE_NAMES: [&str; 2] = ["__Host-ap_session", "ap_session"];

/// A decoded `/.well-known/omnigent.json`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ServerManifest {
    /// Envelope version. Required; a finite JSON number.
    #[serde(deserialize_with = "finite_number")]
    pub manifest_version: f64,
    /// Installed server package version. Informational, not for gating.
    #[serde(default, deserialize_with = "lenient")]
    pub server_version: Option<String>,
    /// Oldest desktop build the server supports; null means no floor.
    #[serde(default, deserialize_with = "lenient")]
    pub min_desktop_version: Option<String>,
    /// Operator display name. Self-asserted: display only, never for trust decisions.
    #[serde(default, deserialize_with = "lenient")]
    pub server_name: Option<String>,
    /// Where server-driven chrome lives.
    #[serde(default, deserialize_with = "lenient")]
    pub ui: Option<ManifestUi>,
    /// Absent on servers that predate the block ("sign in as before"), or without a string `mode`.
    #[serde(default, deserialize_with = "lenient")]
    pub auth: Option<ManifestAuth>,
}

impl ServerManifest {
    /// Decodes a manifest response body.
    ///
    /// # Errors
    ///
    /// The body is not JSON, is not an object, or lacks a numeric `manifest_version`.
    pub fn from_json(bytes: &[u8]) -> Result<Self, serde_json::Error> {
        serde_json::from_slice(bytes)
    }
}

/// The manifest's `ui` block.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ManifestUi {
    /// `"sidebar"` or (older servers) `"titlebar"`.
    #[serde(default, deserialize_with = "lenient")]
    pub server_picker: Option<String>,
}

/// The manifest's `auth` block.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ManifestAuth {
    /// How the server signs users in.
    pub mode: AuthMode,
    /// As sent; use [`ManifestAuth::trusted_session_cookie`] before relying on it.
    #[serde(default, deserialize_with = "lenient")]
    pub session_cookie: Option<String>,
    /// Non-string entries are dropped; null or absent is empty.
    #[serde(default, deserialize_with = "string_list")]
    pub native_redirect_uris: Vec<String>,
}

impl ManifestAuth {
    /// The session cookie name only if it is one the server really uses, and the `__Host-`
    /// variant only for an https server.
    #[must_use]
    pub fn trusted_session_cookie(&self, server_is_https: bool) -> Option<&str> {
        let name = self.session_cookie.as_deref()?;
        if !SESSION_COOKIE_NAMES.contains(&name) {
            return None;
        }
        if name.starts_with("__Host-") && !server_is_https {
            return None;
        }
        Some(name)
    }
}

impl ManifestAuth {
    /// Whether the server's native sign-in accepts `redirect_uri`: an OIDC server, and either a
    /// listed private-use-scheme redirect or an RFC 8252 loopback redirect (which `"oidc"`
    /// always promises).
    #[must_use]
    pub fn accepts_native_redirect(&self, redirect_uri: &str) -> bool {
        self.mode == AuthMode::Oidc
            && (self
                .native_redirect_uris
                .iter()
                .any(|uri| uri == redirect_uri)
                || is_loopback_redirect_uri(redirect_uri))
    }

    /// The session cookie to install when the server offers this app's native sign-in with a
    /// listed `redirect_uri`; `None` keeps the legacy in-web-view flow. Port of
    /// `ServerManifest.nativeSignInCookieName`.
    #[must_use]
    pub fn native_sign_in_cookie(&self, redirect_uri: &str, server_is_https: bool) -> Option<&str> {
        if self.mode != AuthMode::Oidc
            || !self
                .native_redirect_uris
                .iter()
                .any(|uri| uri == redirect_uri)
        {
            return None;
        }
        self.trusted_session_cookie(server_is_https)
    }
}

/// The redirect URI the iOS app registers (`NATIVE_APP_REDIRECT_URIS` in
/// `omnigent/server/routes/auth.py`).
pub const IOS_NATIVE_REDIRECT_URI: &str = "ai.omnigent.ios:/oauth/callback";

/// Whether `raw` is an RFC 8252 loopback redirect the server accepts.
///
/// That is `http://127.0.0.1:<port>` or `http://[::1]:<port>` with an explicit non-zero port, an
/// optional path, and no userinfo, query, fragment, backslash or whitespace. Mirrors
/// `_is_loopback_redirect_uri` on the server.
#[must_use]
pub fn is_loopback_redirect_uri(raw: &str) -> bool {
    if raw.is_empty() || raw.contains(['?', '#', '\\']) || raw.chars().any(char::is_whitespace) {
        return false;
    }
    let Some((scheme, rest)) = raw.split_once("://") else {
        return false;
    };
    if !scheme.eq_ignore_ascii_case("http") {
        return false;
    }
    let Some(after_host) = rest
        .strip_prefix("127.0.0.1:")
        .or_else(|| rest.strip_prefix("[::1]:"))
    else {
        return false;
    };
    let port = after_host.split('/').next().unwrap_or_default();
    !port.is_empty()
        && port.len() <= 5
        && port.bytes().all(|byte| byte.is_ascii_digit())
        && port
            .parse::<u32>()
            .is_ok_and(|port| (1..=65_535).contains(&port))
}

/// `auth.mode`. A mode this client does not know is kept verbatim, never mapped to a known one.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum AuthMode {
    /// OIDC, including the native loopback sign-in.
    Oidc,
    /// Built-in username/password accounts.
    Accounts,
    /// Identity from a trusted reverse-proxy header.
    Header,
    /// An embedding app's own provider.
    Custom,
    /// The server's `"none"`: no sign-in.
    #[cfg_attr(feature = "uniffi", uniffi(name = "Unauthenticated"))]
    None,
    /// A mode newer than this client.
    Unknown {
        /// The mode string as sent.
        value: String,
    },
}

impl AuthMode {
    /// Maps a wire value; anything unrecognized becomes [`AuthMode::Unknown`].
    #[must_use]
    pub fn parse(value: &str) -> Self {
        match value {
            "oidc" => Self::Oidc,
            "accounts" => Self::Accounts,
            "header" => Self::Header,
            "custom" => Self::Custom,
            "none" => Self::None,
            other => Self::Unknown {
                value: other.to_owned(),
            },
        }
    }

    /// The wire value.
    #[must_use]
    pub fn as_str(&self) -> &str {
        match self {
            Self::Oidc => "oidc",
            Self::Accounts => "accounts",
            Self::Header => "header",
            Self::Custom => "custom",
            Self::None => "none",
            Self::Unknown { value } => value,
        }
    }
}

impl fmt::Display for AuthMode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl Serialize for AuthMode {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(self.as_str())
    }
}

impl<'de> Deserialize<'de> for AuthMode {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let value = String::deserialize(deserializer)?;
        Ok(Self::parse(&value))
    }
}

/// A finite JSON number. Strings, booleans and null are rejected.
fn finite_number<'de, D: Deserializer<'de>>(deserializer: D) -> Result<f64, D::Error> {
    match Value::deserialize(deserializer)? {
        Value::Number(number) => number
            .as_f64()
            .filter(|value| value.is_finite())
            .ok_or_else(|| de::Error::custom(format!("{number} is not a finite number"))),
        other => Err(de::Error::invalid_type(unexpected(&other), &"a number")),
    }
}

/// The value as `T`, or `None` when it is null or has another shape.
fn lenient<'de, D, T>(deserializer: D) -> Result<Option<T>, D::Error>
where
    D: Deserializer<'de>,
    T: DeserializeOwned,
{
    let value = Value::deserialize(deserializer)?;
    Ok(T::deserialize(value).ok())
}

fn string_list<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Vec<String>, D::Error> {
    Ok(match Value::deserialize(deserializer)? {
        Value::Array(items) => items
            .into_iter()
            .filter_map(|item| match item {
                Value::String(value) => Some(value),
                _ => None,
            })
            .collect(),
        _ => Vec::new(),
    })
}

fn unexpected(value: &Value) -> de::Unexpected<'_> {
    match value {
        Value::Null => de::Unexpected::Unit,
        Value::Bool(value) => de::Unexpected::Bool(*value),
        Value::Number(_) => de::Unexpected::Other("number"),
        Value::String(value) => de::Unexpected::Str(value),
        Value::Array(_) => de::Unexpected::Seq,
        Value::Object(_) => de::Unexpected::Map,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const IOS: &str = IOS_NATIVE_REDIRECT_URI;

    fn parse(json: &str) -> Result<ServerManifest, serde_json::Error> {
        ServerManifest::from_json(json.as_bytes())
    }

    #[test]
    fn fixture_optionals_and_modes_decode() {
        let dir = env!("CARGO_MANIFEST_DIR");
        let bytes = std::fs::read(format!("{dir}/../../fixtures/manifest/oidc.json")).unwrap();
        let m = ServerManifest::from_json(&bytes).unwrap();
        assert_eq!(m.manifest_version.to_bits(), 1.0_f64.to_bits());
        assert_eq!(m.ui.unwrap().server_picker.as_deref(), Some("sidebar"));
        let auth = m.auth.unwrap();
        assert_eq!(
            (auth.mode, auth.native_redirect_uris.len()),
            (AuthMode::Oidc, 2)
        );

        let len = parse(r#"{"manifest_version":1.5,"server_version":18,"ui":"x"}"#).unwrap();
        assert_eq!(len.manifest_version.to_bits(), 1.5_f64.to_bits());
        assert_eq!(len.server_version, None);
        let filt = parse(r#"{"manifest_version":1,"auth":{"mode":"oidc","native_redirect_uris":["ai.omnigent.ios:/oauth/callback",7,null]}}"#).unwrap();
        assert_eq!(filt.auth.unwrap().native_redirect_uris, [IOS]);

        for (name, mode) in [
            ("oidc", AuthMode::Oidc),
            ("accounts", AuthMode::Accounts),
            ("header", AuthMode::Header),
            ("custom", AuthMode::Custom),
            ("none", AuthMode::None),
        ] {
            let raw = format!(r#"{{"manifest_version":1,"auth":{{"mode":"{name}"}}}}"#);
            assert_eq!(mode.as_str(), name);
            assert_eq!(parse(&raw).unwrap().auth.unwrap().mode, mode);
        }
        for unknown in ["saml", "OIDC"] {
            let raw = format!(r#"{{"manifest_version":2,"auth":{{"mode":"{unknown}"}}}}"#);
            let mode = parse(&raw).unwrap().auth.unwrap().mode;
            assert_eq!(
                mode,
                AuthMode::Unknown {
                    value: unknown.into()
                }
            );
            let json = serde_json::to_string(&mode).unwrap();
            assert_eq!(serde_json::from_str::<AuthMode>(&json).unwrap(), mode);
        }
        for val in [r#""oidc""#, "null", "{}", r#"{"mode":3}"#] {
            assert_eq!(
                parse(&format!(r#"{{"manifest_version":1,"auth":{val}}}"#))
                    .unwrap()
                    .auth,
                None
            );
        }
        for bad in [
            r#"{"manifest_version":1,"auth":"#,
            r#"{"manifest_version":"1"}"#,
            r#"{"auth":{"mode":"oidc"}}"#,
        ] {
            assert!(parse(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn cookie_trust_and_redirect_policy() {
        let auth_of = |s: &str| parse(s).unwrap().auth.unwrap();
        let bad_c =
            auth_of(r#"{"manifest_version":1,"auth":{"mode":"oidc","session_cookie":"session"}}"#);
        assert_eq!(bad_c.trusted_session_cookie(true), None);
        let host = auth_of(
            r#"{"manifest_version":1,"auth":{"mode":"oidc","session_cookie":"__Host-ap_session","native_redirect_uris":["ai.omnigent.ios:/oauth/callback"]}}"#,
        );
        assert_eq!(host.trusted_session_cookie(false), None);
        assert_eq!(
            host.native_sign_in_cookie(IOS, true),
            Some("__Host-ap_session")
        );
        assert!(host.accepts_native_redirect(IOS));
        let plain = ManifestAuth {
            session_cookie: Some("ap_session".into()),
            ..host
        };
        assert_eq!(plain.trusted_session_cookie(false), Some("ap_session"));

        for body in [
            r#"{"manifest_version":1,"auth":{"mode":"oidc","session_cookie":"__Host-ap_session"}}"#,
            r#"{"manifest_version":1,"auth":{"mode":"oidc","native_redirect_uris":["ai.omnigent.ios:/oauth/callback"]}}"#,
            r#"{"manifest_version":1,"auth":{"mode":"accounts","session_cookie":"__Host-ap_session","native_redirect_uris":["ai.omnigent.ios:/oauth/callback"]}}"#,
        ] {
            assert_eq!(auth_of(body).native_sign_in_cookie(IOS, true), None);
        }
        for ok in
            "http://127.0.0.1:53682/cb http://[::1]:8080/cb HTTP://127.0.0.1:65535/x".split(' ')
        {
            assert!(is_loopback_redirect_uri(ok), "{ok}");
        }
        let bads = "http://127.0.0.1/cb http://127.0.0.1:0/cb http://localhost:8080/cb https://127.0.0.1:8080/cb http://u@127.0.0.1:8080/cb http://127.0.0.1:8080/cb?x=1";
        for bad in bads.split(' ').chain(["", IOS]) {
            assert!(!is_loopback_redirect_uri(bad), "{bad}");
        }
        let oidc = ManifestAuth {
            mode: AuthMode::Oidc,
            session_cookie: None,
            native_redirect_uris: Vec::new(),
        };
        assert!(
            oidc.accepts_native_redirect("http://127.0.0.1:53682/cb")
                && !oidc.accepts_native_redirect(IOS)
        );
    }
}
