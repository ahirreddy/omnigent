//! Databricks token bundle, token-endpoint decoding, and versioned secure-store record.

use serde_json::{Map, Value, json};

use super::error::DatabricksError;
use super::issuer::OAuthIssuer;
use crate::auth::{SecretString, TokenSet};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_structs};

pub_consts! {
    pub const APPLE_REFERENCE_DATE_UNIX_MS: u64 = 978_307_200_000 => "Milliseconds from Unix epoch to 2001-01-01T00:00:00Z.";
    pub const RECORD_VERSION_LEGACY: u64 = 1 => "Credential record version without an issuer.";
    pub const RECORD_VERSION_ISSUER: u64 = 2 => "Credential record version with an issuer.";
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct DatabricksTokens => "Opaque Databricks token bundle." {
        pub access_token: SecretString, pub refresh_token: SecretString, pub expires_at_ms: u64, pub issuer: Option<OAuthIssuer>,
    }
}

impl DatabricksTokens {
    methods! {
        #[must_use] pub fn is_valid(&self) -> bool => "Whether both tokens are non-empty and free of whitespace/control chars." {
            is_opaque_token(self.access_token.expose()) && is_opaque_token(self.refresh_token.expose())
        }
        #[must_use] pub fn to_token_set(&self) -> TokenSet => "Bundle as shared [`TokenSet`]." {
            build! { TokenSet { access_token: self.access_token.clone(), refresh_token: Some(self.refresh_token.clone()), expires_at_ms: Some(self.expires_at_ms), user_id: None } }
        }
        #[must_use] pub const fn record_version(&self) -> u64 => "Record version this bundle is stored as." {
            choose! { self.issuer.is_some() => RECORD_VERSION_ISSUER; RECORD_VERSION_LEGACY }
        }
    }
}

fn string_field<'a>(object: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    object.get(key).and_then(Value::as_str)
}

methods! {
    fn is_opaque_token(token: &str) -> bool { !token.is_empty() && !token.chars().any(|c| c.is_whitespace() || c.is_control()) }
    /// Decodes a token-endpoint body.
    /// # Errors
    /// [`DatabricksError::InvalidTokenResponse`].
    pub fn tokens_from_response(body: &[u8], requested_at_ms: u64, previous_refresh_token: Option<&SecretString>, issuer: Option<OAuthIssuer>) -> Result<DatabricksTokens, DatabricksError> {
        let invalid = || DatabricksError::InvalidTokenResponse;
        let value: Value = serde_json::from_slice(body).map_err(|_| invalid())?;
        let obj = value.as_object().ok_or_else(invalid)?;
        let (access, kind) = (string_field(obj, "access_token").ok_or_else(invalid)?, string_field(obj, "token_type").ok_or_else(invalid)?);
        let expires_in = obj.get("expires_in").and_then(Value::as_f64).ok_or_else(invalid)?;
        let refresh = lut! { obj.get("refresh_token");
            Some(v) => SecretString::new(v.as_str().ok_or_else(invalid)?);
            None => previous_refresh_token.cloned().ok_or_else(invalid)?;
        };
        if !kind.eq_ignore_ascii_case("bearer") || !expires_in.is_finite() || expires_in <= 0.0 { return Err(invalid()); }
        let lifetime_ms = ms_from_f64(expires_in * 1000.0).ok_or_else(invalid)?;
        let tokens = build! { DatabricksTokens { access_token: SecretString::new(access), refresh_token: refresh, expires_at_ms: requested_at_ms.saturating_add(lifetime_ms), issuer } };
        choose! { tokens.is_valid() => Ok(tokens); Err(invalid()) }
    }
    /// Encodes `tokens` as a credential record.
    /// # Errors
    /// [`DatabricksError::InvalidCredentialData`].
    pub fn encode_record(tokens: &DatabricksTokens) -> Result<Vec<u8>, DatabricksError> {
        if !tokens.is_valid() { return Err(DatabricksError::InvalidCredentialData); }
        let mut inner = Map::from_iter([
            ("accessToken".into(), Value::String(tokens.access_token.expose().to_owned())),
            ("refreshToken".into(), Value::String(tokens.refresh_token.expose().to_owned())),
            ("expiresAt".into(), json!(seconds_since_reference_date(tokens.expires_at_ms))),
        ]);
        if let Some(iss) = &tokens.issuer { inner.insert("issuer".into(), Value::String(iss.as_str().to_owned())); }
        serde_json::to_vec(&json!({"version": tokens.record_version(), "tokens": Value::Object(inner)})).map_err(|_| DatabricksError::InvalidCredentialData)
    }
    /// Decodes a credential record.
    /// # Errors
    /// [`DatabricksError::InvalidCredentialData`].
    pub fn decode_record(bytes: &[u8]) -> Result<DatabricksTokens, DatabricksError> {
        let invalid = || DatabricksError::InvalidCredentialData;
        let value: Value = serde_json::from_slice(bytes).map_err(|_| invalid())?;
        let (version, inner) = (value.get("version").and_then(Value::as_u64).ok_or_else(invalid)?, value.get("tokens").and_then(Value::as_object).ok_or_else(invalid)?);
        let (access, refresh) = (string_field(inner, "accessToken").ok_or_else(invalid)?, string_field(inner, "refreshToken").ok_or_else(invalid)?);
        let expires_at = inner.get("expiresAt").and_then(Value::as_f64).ok_or_else(invalid)?;
        let issuer = lut! { inner.get("issuer");
            None | Some(Value::Null) => None;
            Some(Value::String(raw)) => Some(OAuthIssuer::parse(raw).map_err(|_| invalid())?);
            Some(_) => return Err(invalid());
        };
        let tokens = build! { DatabricksTokens {
            access_token: SecretString::new(access), refresh_token: SecretString::new(refresh),
            expires_at_ms: unix_ms_from_reference_seconds(expires_at).ok_or_else(invalid)?, issuer,
        } };
        choose! { version == tokens.record_version() && tokens.is_valid() => Ok(tokens); Err(invalid()) }
    }
    fn seconds_since_reference_date(unix_ms: u64) -> f64 { (f64_from_ms(unix_ms) - f64_from_ms(APPLE_REFERENCE_DATE_UNIX_MS)) / 1000.0 }
    fn unix_ms_from_reference_seconds(seconds: f64) -> Option<u64> {
        seconds.is_finite().then(|| ms_from_f64(seconds.mul_add(1000.0, f64_from_ms(APPLE_REFERENCE_DATE_UNIX_MS)))).flatten()
    }
    #[allow(clippy::as_conversions, clippy::cast_possible_truncation, clippy::cast_sign_loss, reason = "range-checked float to integer conversion; `as` saturates and NaN is rejected first")]
    fn ms_from_f64(ms: f64) -> Option<u64> { if ms.is_nan() { None } else if ms <= 0.0 { Some(0) } else { Some(ms.round() as u64) } }
    #[allow(clippy::as_conversions, clippy::cast_precision_loss, reason = "millisecond instants are far below 2^53, so the conversion is exact")]
    const fn f64_from_ms(ms: u64) -> f64 { ms as f64 }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::databricks::test_support::{ACCOUNT_ISSUER, TOKEN_BODY, tokens};
    use crate::testing::eqs;

    #[test]
    fn token_response_and_record_codec() {
        use DatabricksError as E;
        let dec = tokens_from_response(TOKEN_BODY.as_bytes(), 1_000_000, None, None).unwrap();
        let no_ref = br#"{"access_token":"new","token_type":"Bearer","expires_in":120}"#;
        let prev = SecretString::new("old-refresh");
        for bad in [
            r#"{"access_token":"","refresh_token":"r","token_type":"Bearer","expires_in":120}"#,
            r#"{"access_token":"a","refresh_token":"r","token_type":"Basic","expires_in":120}"#,
            r#"{"access_token":"a","refresh_token":"r","token_type":"Bearer","expires_in":0}"#,
            r#"{"access_token":"a","refresh_token":null,"token_type":"Bearer","expires_in":120}"#,
            "not json",
        ] {
            assert_eq!(
                tokens_from_response(bad.as_bytes(), 0, Some(&prev), None),
                Err(E::InvalidTokenResponse),
                "{bad}"
            );
        }
        let legacy = tokens("a", "r", 3_000_000, None);
        let aware = tokens(
            "a",
            "r",
            3_000_000,
            Some(OAuthIssuer::parse(ACCOUNT_ISSUER).unwrap()),
        );
        let (v1, v2) = (
            encode_record(&legacy).unwrap(),
            encode_record(&aware).unwrap(),
        );
        let swift = format!(
            r#"{{"version":2,"tokens":{{"accessToken":"a","refreshToken":"r","expiresAt":12.5,"issuer":"{ACCOUNT_ISSUER}"}}}}"#
        );
        let past = br#"{"version":1,"tokens":{"accessToken":"a","refreshToken":"r","expiresAt":-63114076800}}"#;
        for bad in [
            "not-json".to_owned(),
            r#"{"version":99,"tokens":{"accessToken":"a","refreshToken":"r","expiresAt":1000}}"#.into(),
            r#"{"version":2,"tokens":{"accessToken":"a","refreshToken":"r","expiresAt":1000}}"#.into(),
            r#"{"version":2,"tokens":{"accessToken":"a","refreshToken":"r","expiresAt":1000,"issuer":"https://example.com/oidc"}}"#.into(),
            format!(r#"{{"version":1,"tokens":{{"accessToken":"a","refreshToken":"r","expiresAt":1000,"issuer":"{ACCOUNT_ISSUER}"}}}}"#),
        ] { assert_eq!(decode_record(bad.as_bytes()), Err(E::InvalidCredentialData), "{bad}"); }
        assert!(!format!("{dec:?}").contains("opaque-access"));
        eqs! {
            (dec.access_token.expose(), dec.refresh_token.expose(), dec.expires_at_ms, dec.to_token_set().expires_at_ms) => ("opaque-access", "opaque-refresh", 1_120_000, Some(1_120_000));
            (tokens_from_response(no_ref, 0, Some(&prev), None).unwrap().refresh_token.expose(), tokens_from_response(no_ref, 0, None, None)) => ("old-refresh", Err(E::InvalidTokenResponse));
            (serde_json::from_slice::<Value>(&v1).unwrap()["version"].clone(), decode_record(&v1).unwrap()) => (json!(1), legacy);
            (serde_json::from_slice::<Value>(&v2).unwrap()["version"].clone(), decode_record(&v2).unwrap()) => (json!(2), aware);
            (decode_record(swift.as_bytes()).unwrap().expires_at_ms, decode_record(past).unwrap().expires_at_ms) => (APPLE_REFERENCE_DATE_UNIX_MS + 12_500, 0);
            (unix_ms_from_reference_seconds(f64::NAN), encode_record(&tokens("bad token", "r", 0, None))) => (None, Err(E::InvalidCredentialData));
        }
    }
}
