//! `GET /.well-known/omnigent.json` manifest model and redirect checks.

use crate::wire_enum::{pub_structs, wire_enum};
use serde::de::{self, DeserializeOwned, Deserializer};
use serde::{Deserialize, Serialize};
use serde_json::Value;

pub const MANIFEST_PATH: &str = "/.well-known/omnigent.json";
pub const IOS_NATIVE_REDIRECT_URI: &str = "ai.omnigent.ios:/oauth/callback";
const SESSION_COOKIE_NAMES: [&str; 2] = ["__Host-ap_session", "ap_session"];

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct ServerManifest {
        #[serde(deserialize_with = "finite_number")] manifest_version: f64,
        #[serde(default, deserialize_with = "lenient")] server_version: Option<String>,
        #[serde(default, deserialize_with = "lenient")] min_desktop_version: Option<String>,
        #[serde(default, deserialize_with = "lenient")] server_name: Option<String>,
        #[serde(default, deserialize_with = "lenient")] ui: Option<ManifestUi>,
        #[serde(default, deserialize_with = "lenient")] auth: Option<ManifestAuth>,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
    pub struct ManifestUi {
        #[serde(default, deserialize_with = "lenient")] server_picker: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct ManifestAuth {
        mode: AuthMode,
        #[serde(default, deserialize_with = "lenient")] session_cookie: Option<String>,
        #[serde(default, deserialize_with = "string_list")] native_redirect_uris: Vec<String>,
    }
}

impl ServerManifest {
    pub fn from_json(bytes: &[u8]) -> Result<Self, serde_json::Error> {
        serde_json::from_slice(bytes)
    }
}

impl ManifestAuth {
    #[must_use]
    pub fn trusted_session_cookie(&self, server_is_https: bool) -> Option<&str> {
        let name = self.session_cookie.as_deref()?;
        (SESSION_COOKIE_NAMES.contains(&name) && (server_is_https || !name.starts_with("__Host-")))
            .then_some(name)
    }

    #[must_use]
    pub fn accepts_native_redirect(&self, redirect_uri: &str) -> bool {
        self.mode == AuthMode::Oidc
            && (self.native_redirect_uris.iter().any(|u| u == redirect_uri)
                || is_loopback_redirect_uri(redirect_uri))
    }

    #[must_use]
    pub fn native_sign_in_cookie(&self, redirect_uri: &str, server_is_https: bool) -> Option<&str> {
        (self.mode == AuthMode::Oidc && self.native_redirect_uris.iter().any(|u| u == redirect_uri))
            .then(|| self.trusted_session_cookie(server_is_https))
            .flatten()
    }
}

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
        && port.bytes().all(|b| b.is_ascii_digit())
        && port.parse::<u32>().is_ok_and(|p| (1..=65_535).contains(&p))
}

wire_enum! {
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum AuthMode {
        Oidc = "oidc", Accounts = "accounts", Header = "header", Custom = "custom",
        #[cfg_attr(feature = "uniffi", uniffi(name = "Unauthenticated"))] None = "none",
    }
}

fn finite_number<'de, D: Deserializer<'de>>(deserializer: D) -> Result<f64, D::Error> {
    match Value::deserialize(deserializer)? {
        Value::Number(n) => n
            .as_f64()
            .filter(|v| v.is_finite())
            .ok_or_else(|| de::Error::custom(format!("{n} is not a finite number"))),
        other => Err(de::Error::invalid_type(unexpected(&other), &"a number")),
    }
}

fn lenient<'de, D: Deserializer<'de>, T: DeserializeOwned>(
    deserializer: D,
) -> Result<Option<T>, D::Error> {
    Ok(T::deserialize(Value::deserialize(deserializer)?).ok())
}

fn string_list<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Vec<String>, D::Error> {
    Ok(match Value::deserialize(deserializer)? {
        Value::Array(items) => items
            .into_iter()
            .filter_map(|i| match i {
                Value::String(v) => Some(v),
                _ => None,
            })
            .collect(),
        _ => Vec::new(),
    })
}

fn unexpected(value: &Value) -> de::Unexpected<'_> {
    match value {
        Value::Null => de::Unexpected::Unit,
        Value::Bool(v) => de::Unexpected::Bool(*v),
        Value::Number(_) => de::Unexpected::Other("number"),
        Value::String(v) => de::Unexpected::Str(v),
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
            let raw = format!(r#"{{"manifest_version":1,"auth":{val}}}"#);
            assert_eq!(parse(&raw).unwrap().auth, None);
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
        let mut plain = host;
        plain.session_cookie = Some("ap_session".into());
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
        assert!(oidc.accepts_native_redirect("http://127.0.0.1:53682/cb"));
        assert!(!oidc.accepts_native_redirect(IOS));
    }
}
