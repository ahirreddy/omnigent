//! One authorization-code + PKCE attempt. Port of
//! `web/ios/Omnigent/DatabricksOAuthAttempt.swift`.
//!
//! The attempt's `state` and verifier are transient: never persisted, logged, or handed to page
//! JavaScript. `Debug` redacts both.

use std::fmt;

use url::Url;

use super::config::OAuthConfiguration;
use super::error::DatabricksError;
use super::issuer::OAuthIssuer;
use super::query;
use super::scope::CredentialScope;
use crate::auth::pkce::{self, CODE_CHALLENGE_METHOD};
use crate::auth::{EntropySource, SecretString};
use crate::http::{HttpHeader, HttpRequest};

/// The scopes every Databricks sign-in requests.
pub const OAUTH_SCOPE: &str = "all-apis offline_access";

/// A validated browser callback: the code to exchange and the issuer that must receive it.
#[derive(Clone, PartialEq, Eq)]
pub struct AuthorizationResponse {
    /// The authorization code (percent-decoded).
    pub code: SecretString,
    /// The callback's `iss`, or the workspace's own `/oidc` issuer when the callback has none.
    pub issuer: OAuthIssuer,
}

impl fmt::Debug for AuthorizationResponse {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("AuthorizationResponse")
            .field("code", &self.code)
            .field("issuer", &self.issuer)
            .finish()
    }
}

/// Transient material for one sign-in.
#[derive(Clone, PartialEq, Eq)]
pub struct OAuthAttempt {
    configuration: OAuthConfiguration,
    scope: CredentialScope,
    state: SecretString,
    verifier: SecretString,
}

impl fmt::Debug for OAuthAttempt {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("OAuthAttempt")
            .field("scope", &self.scope)
            .field("state", &self.state)
            .field("verifier", &self.verifier)
            .finish_non_exhaustive()
    }
}

impl OAuthAttempt {
    /// A fresh attempt for `workspace_url` with a new `state` and verifier from `entropy`.
    ///
    /// # Errors
    ///
    /// [`DatabricksError::InvalidWorkspace`] for a URL that is not an https Databricks workspace
    /// (see [`CredentialScope::new`]); [`DatabricksError::RandomGenerationFailed`] when the host
    /// RNG fails.
    pub fn new(
        workspace_url: &Url,
        configuration: &OAuthConfiguration,
        entropy: &dyn EntropySource,
    ) -> Result<Self, DatabricksError> {
        // A loopback client must be bound to its listener's port first.
        if !configuration.is_usable() {
            return Err(DatabricksError::InvalidRedirectUrl);
        }
        let scope = CredentialScope::new(workspace_url, configuration)?;
        let state = pkce::random_value(entropy).map_err(DatabricksError::RandomGenerationFailed)?;
        let verifier =
            pkce::random_value(entropy).map_err(DatabricksError::RandomGenerationFailed)?;
        Ok(Self {
            configuration: configuration.clone(),
            scope,
            state: SecretString::new(state),
            verifier: SecretString::new(verifier),
        })
    }

    /// The client configuration.
    #[must_use]
    pub const fn configuration(&self) -> &OAuthConfiguration {
        &self.configuration
    }

    /// The credential scope this attempt signs in to.
    #[must_use]
    pub const fn scope(&self) -> &CredentialScope {
        &self.scope
    }

    /// The CSRF `state` value.
    #[must_use]
    pub const fn state(&self) -> &SecretString {
        &self.state
    }

    /// The PKCE verifier.
    #[must_use]
    pub const fn verifier(&self) -> &SecretString {
        &self.verifier
    }

    /// `<workspace>/oidc/v1/authorize` with the public-client PKCE (S256) parameters and the
    /// selected `o=`. Values are percent-encoded so a literal `+` never reads as a space.
    #[must_use]
    pub fn authorization_url(&self) -> String {
        let challenge = pkce::code_challenge_s256(self.verifier.expose());
        let mut fields = vec![
            ("client_id", self.configuration.client_id()),
            ("redirect_uri", self.configuration.redirect_uri()),
            ("response_type", "code"),
            ("scope", OAUTH_SCOPE),
            ("state", self.state.expose()),
            ("code_challenge", challenge.as_str()),
            ("code_challenge_method", CODE_CHALLENGE_METHOD),
        ];
        if let Some(id) = self.scope.workspace_id() {
            fields.push(("o", id));
        }
        let query = String::from_utf8(pkce::form_body(&fields)).unwrap_or_default();
        format!(
            "{}/oidc/v1/authorize?{query}",
            self.scope.workspace_origin()
        )
    }

    /// Validates the browser callback: the configured redirect, exactly one matching `state`,
    /// then either one non-empty `error` (mapped to a fixed error, description discarded) or one
    /// non-empty `code`, and at most one `iss`.
    ///
    /// # Errors
    ///
    /// [`DatabricksError::InvalidCallback`], [`DatabricksError::AuthorizationDenied`],
    /// [`DatabricksError::AuthorizationFailed`] or [`DatabricksError::InvalidIssuer`].
    pub fn authorization_response(
        &self,
        callback: &Url,
    ) -> Result<AuthorizationResponse, DatabricksError> {
        if !self.configuration.matches_callback(callback) {
            return Err(DatabricksError::InvalidCallback);
        }
        let items = query::items(callback.query().unwrap_or_default())
            .ok_or(DatabricksError::InvalidCallback)?;
        match query::values(&items, "state").as_slice() {
            [Some(state)] if *state == self.state.expose() => {}
            _ => return Err(DatabricksError::InvalidCallback),
        }
        let codes = query::values(&items, "code");
        let errors = query::values(&items, "error");
        if !errors.is_empty() {
            return match errors.as_slice() {
                [Some("access_denied")] if codes.is_empty() => {
                    Err(DatabricksError::AuthorizationDenied)
                }
                [Some(error)] if codes.is_empty() && !error.is_empty() => {
                    Err(DatabricksError::AuthorizationFailed)
                }
                _ => Err(DatabricksError::InvalidCallback),
            };
        }
        let code = match codes.as_slice() {
            [Some(code)] if !code.is_empty() => SecretString::new(*code),
            _ => return Err(DatabricksError::InvalidCallback),
        };
        let issuer = match query::values(&items, "iss").as_slice() {
            [] => OAuthIssuer::workspace(self.scope.workspace_origin_url())?,
            [Some(raw)] if !raw.is_empty() => OAuthIssuer::parse(raw)?,
            _ => return Err(DatabricksError::InvalidIssuer),
        };
        Ok(AuthorizationResponse { code, issuer })
    }

    /// The authorization-code token request. No client secret; every value is form-encoded.
    #[must_use]
    pub fn token_request(&self, code: &SecretString, issuer: Option<&OAuthIssuer>) -> HttpRequest {
        token_request(
            &self.scope,
            &[
                ("grant_type", "authorization_code"),
                ("redirect_uri", self.configuration.redirect_uri()),
                ("scope", OAUTH_SCOPE),
                ("code_verifier", self.verifier.expose()),
                ("code", code.expose()),
            ],
            issuer,
        )
    }
}

/// A token-endpoint `POST`: `<issuer>/v1/token`, or the legacy `<workspace>/oidc/v1/token` when
/// there is no issuer. The body is `client_id` followed by `fields`.
#[must_use]
pub fn token_request(
    scope: &CredentialScope,
    fields: &[(&str, &str)],
    issuer: Option<&OAuthIssuer>,
) -> HttpRequest {
    let url = issuer.map_or_else(
        || format!("{}/oidc/v1/token", scope.workspace_origin()),
        OAuthIssuer::token_endpoint,
    );
    let mut form = vec![("client_id", scope.client_id())];
    form.extend_from_slice(fields);
    HttpRequest {
        method: "POST".into(),
        url,
        headers: vec![
            HttpHeader::new("Content-Type", "application/x-www-form-urlencoded"),
            HttpHeader::new("Accept", "application/json"),
        ],
        body: Some(pkce::form_body(&form)),
    }
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;

    use super::*;
    use crate::auth::databricks::test_support::{
        ACCOUNT_ISSUER, REDIRECT, attempt_for, config, config_with, form_fields, url,
    };
    use crate::auth::testing::{
        APPS_DOMAIN, AZURE_WORKSPACE_DOMAIN, FixedEntropy, WORKSPACE_DOMAIN, header,
    };

    fn workspace() -> String {
        format!("https://dbc-123.cloud.{WORKSPACE_DOMAIN}")
    }

    fn callback(query: &str) -> Url {
        url(&format!("{REDIRECT}?{query}"))
    }

    #[test]
    fn authorize_url_uses_workspace_pkce_fresh_entropy_and_rejects_bad_workspaces() {
        let entropy = FixedEntropy::counting();
        let attempt = OAuthAttempt::new(
            &url(&format!(
                "https://DBC-123.cloud.{WORKSPACE_DOMAIN}/omnigent/c/abc?o=123&view=chat"
            )),
            &config_with("client+&value"),
            &entropy,
        )
        .unwrap();
        let parsed = Url::parse(&attempt.authorization_url()).unwrap();
        assert_eq!(parsed.path(), "/oidc/v1/authorize");
        assert!(!parsed.query().unwrap().contains('+'));
        let query: BTreeMap<String, String> = query::items(parsed.query().unwrap())
            .unwrap()
            .into_iter()
            .map(|i| (i.name, i.value.unwrap()))
            .collect();
        assert_eq!(query["client_id"], "client+&value");
        assert_eq!(
            query["code_challenge"],
            pkce::code_challenge_s256(attempt.verifier().expose())
        );
        assert_eq!(query["o"], "123");
        assert!(!query.contains_key("view") && !query.contains_key("code_verifier"));

        let second = attempt_for(&workspace(), &entropy);
        assert_ne!(attempt.state(), second.state());
        assert!(!format!("{attempt:?}").contains(attempt.verifier().expose()));
        assert!(matches!(
            OAuthAttempt::new(&url(&workspace()), &config(), &FixedEntropy::failing()),
            Err(DatabricksError::RandomGenerationFailed(_))
        ));

        let unbound =
            OAuthConfiguration::new("client", crate::auth::databricks::config::LOOPBACK_REDIRECT)
                .unwrap();
        assert_eq!(
            OAuthAttempt::new(&url(&workspace()), &unbound, &entropy).map(|_| ()),
            Err(DatabricksError::InvalidRedirectUrl)
        );
        for bad in [
            format!("http://dbc-123.cloud.{WORKSPACE_DOMAIN}"),
            format!("https://my-app.{APPS_DOMAIN}"),
            "https://databricks.com.example.org".to_owned(),
            format!("https://dbc-123.cloud.{WORKSPACE_DOMAIN}:8443"),
        ] {
            assert_eq!(
                OAuthAttempt::new(&url(&bad), &config(), &entropy),
                Err(DatabricksError::InvalidWorkspace),
                "{bad}"
            );
        }
    }

    #[test]
    fn callback_validates_redirect_state_issuer_and_sanitizes_provider_errors() {
        let attempt = attempt_for(&workspace(), &FixedEntropy::counting());
        let state = attempt.state().expose().to_owned();
        let ok = attempt
            .authorization_response(&callback(&format!("state={state}&code=code%2Bvalue")))
            .unwrap();
        assert_eq!(ok.code.expose(), "code+value");
        assert_eq!(ok.issuer.as_str(), format!("{}/oidc", workspace()));
        let with_iss = attempt
            .authorization_response(&callback(&format!(
                "state={state}&code=c&iss={}",
                pkce::percent_encode(ACCOUNT_ISSUER)
            )))
            .unwrap();
        assert_eq!(with_iss.issuer.as_str(), ACCOUNT_ISSUER);

        for bad in [
            format!("https://example.org/mobile-redirect?state={state}&code=v"),
            format!("{REDIRECT}?state=wrong&code=v"),
            format!("{REDIRECT}?state={state}&code=v#frag"),
            format!("{REDIRECT}?state={state}&code=a&code=b"),
            format!("{REDIRECT}?state={state}&code=v&error=access_denied"),
            format!("{REDIRECT}?error=access_denied"),
        ] {
            assert_eq!(
                attempt.authorization_response(&url(&bad)),
                Err(DatabricksError::InvalidCallback),
                "{bad}"
            );
        }
        assert_eq!(
            attempt.authorization_response(&callback(&format!(
                "state={state}&code=c&iss=https://example.com/oidc"
            ))),
            Err(DatabricksError::InvalidIssuer)
        );

        let denied = attempt
            .authorization_response(&callback(&format!(
                "state={state}&error=access_denied&error_description=secret"
            )))
            .unwrap_err();
        assert_eq!(denied, DatabricksError::AuthorizationDenied);
        assert!(!denied.to_string().contains("secret"));
    }

    #[test]
    fn token_request_percent_encodes_opaque_values_without_secrets_in_url() {
        let attempt = OAuthAttempt::new(
            &url(&format!(
                "https://adb-123.{AZURE_WORKSPACE_DOMAIN}/omnigent"
            )),
            &config_with("client+&value"),
            &FixedEntropy::counting(),
        )
        .unwrap();
        let req = attempt.token_request(&SecretString::new("code+/=& value"), None);
        assert_eq!(
            req.url,
            format!("https://adb-123.{AZURE_WORKSPACE_DOMAIN}/oidc/v1/token")
        );
        assert_eq!(header(&req, "Authorization"), None);
        let fields = form_fields(&req);
        assert_eq!(fields["code"], "code+/=& value");
        assert_eq!(fields["code_verifier"], attempt.verifier().expose());
        assert_eq!(fields["client_id"], "client+&value");
        assert!(!fields.contains_key("client_secret"));
        assert!(!crate::auth::testing::body_text(&req).contains('+'));
    }
}
