//! One authorization-code + PKCE attempt.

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
use crate::macros::{build, fmt, lut, methods, pub_consts, pub_structs};

pub_consts! {
    pub const OAUTH_SCOPE: &str = "all-apis offline_access" => "The scopes every Databricks sign-in requests.";
}

pub_structs! {
    #[derive(Clone, PartialEq, Eq)] pub struct AuthorizationResponse => "A validated browser callback: code and issuer." {
        pub code: SecretString, pub issuer: OAuthIssuer,
    }
    #[derive(Clone, PartialEq, Eq)] pub struct OAuthAttempt => "Transient material for one sign-in." {
        configuration: OAuthConfiguration, scope: CredentialScope, state: SecretString, verifier: SecretString,
    }
}

impl fmt::Debug for AuthorizationResponse {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("AuthorizationResponse")
            .field("code", &self.code)
            .field("issuer", &self.issuer)
            .finish()
    }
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
    methods! {
        /// A fresh attempt for `workspace_url` with a new `state` and verifier from `entropy`.
        /// # Errors
        /// [`DatabricksError::InvalidRedirectUrl`], [`DatabricksError::InvalidWorkspace`], or [`DatabricksError::RandomGenerationFailed`].
        pub fn new(workspace_url: &Url, configuration: &OAuthConfiguration, entropy: &dyn EntropySource) -> Result<Self, DatabricksError> {
            if !configuration.is_usable() { return Err(DatabricksError::InvalidRedirectUrl); }
            let scope = CredentialScope::new(workspace_url, configuration)?;
            let state = pkce::random_value(entropy).map_err(DatabricksError::RandomGenerationFailed)?;
            let verifier = pkce::random_value(entropy).map_err(DatabricksError::RandomGenerationFailed)?;
            Ok(build! { Self { configuration: configuration.clone(), scope, state: SecretString::new(state), verifier: SecretString::new(verifier) } })
        }
        #[must_use] pub const fn configuration(&self) -> &OAuthConfiguration => "The client configuration." { &self.configuration }
        #[must_use] pub const fn scope(&self) -> &CredentialScope => "The credential scope." { &self.scope }
        #[must_use] pub const fn state(&self) -> &SecretString => "The CSRF `state` value." { &self.state }
        #[must_use] pub const fn verifier(&self) -> &SecretString => "The PKCE verifier." { &self.verifier }
        #[must_use] pub fn authorization_url(&self) -> String => "`<workspace>/oidc/v1/authorize` with PKCE S256 parameters." {
            let challenge = pkce::code_challenge_s256(self.verifier.expose());
            let mut fields = vec![
                ("client_id", self.configuration.client_id()), ("redirect_uri", self.configuration.redirect_uri()),
                ("response_type", "code"), ("scope", OAUTH_SCOPE), ("state", self.state.expose()),
                ("code_challenge", challenge.as_str()), ("code_challenge_method", CODE_CHALLENGE_METHOD),
            ];
            if let Some(id) = self.scope.workspace_id() { fields.push(("o", id)); }
            let query = String::from_utf8(pkce::form_body(&fields)).unwrap_or_default();
            fmt! { "{}/oidc/v1/authorize?{query}", self.scope.workspace_origin() }
        }
        /// Validates the browser callback.
        /// # Errors
        /// [`DatabricksError::InvalidCallback`], [`DatabricksError::AuthorizationDenied`], [`DatabricksError::AuthorizationFailed`], or [`DatabricksError::InvalidIssuer`].
        pub fn authorization_response(&self, callback: &Url) -> Result<AuthorizationResponse, DatabricksError> {
            if !self.configuration.matches_callback(callback) { return Err(DatabricksError::InvalidCallback); }
            let items = query::items(callback.query().unwrap_or_default()).ok_or(DatabricksError::InvalidCallback)?;
            match query::values(&items, "state").as_slice() { [Some(s)] if *s == self.state.expose() => {} _ => return Err(DatabricksError::InvalidCallback) }
            let (codes, errors) = (query::values(&items, "code"), query::values(&items, "error"));
            if !errors.is_empty() {
                return lut! { errors.as_slice();
                    [Some("access_denied")] if codes.is_empty() => Err(DatabricksError::AuthorizationDenied);
                    [Some(e)] if codes.is_empty() && !e.is_empty() => Err(DatabricksError::AuthorizationFailed);
                    _ => Err(DatabricksError::InvalidCallback);
                };
            }
            let code = lut! { codes.as_slice(); [Some(c)] if !c.is_empty() => SecretString::new(*c); _ => return Err(DatabricksError::InvalidCallback); };
            let issuer = lut! { query::values(&items, "iss").as_slice();
                [] => OAuthIssuer::workspace(self.scope.workspace_origin_url())?;
                [Some(raw)] if !raw.is_empty() => OAuthIssuer::parse(raw)?;
                _ => return Err(DatabricksError::InvalidIssuer);
            };
            Ok(build! { AuthorizationResponse { code, issuer } })
        }
        #[must_use] pub fn token_request(&self, code: &SecretString, issuer: Option<&OAuthIssuer>) -> HttpRequest => "Authorization-code token request." {
            token_request(&self.scope, &[
                ("grant_type", "authorization_code"), ("redirect_uri", self.configuration.redirect_uri()),
                ("scope", OAUTH_SCOPE), ("code_verifier", self.verifier.expose()), ("code", code.expose()),
            ], issuer)
        }
    }
}

methods! {
    #[must_use] pub fn token_request(scope: &CredentialScope, fields: &[(&str, &str)], issuer: Option<&OAuthIssuer>) -> HttpRequest => "Token-endpoint `POST`." {
        let url = issuer.map_or_else(|| fmt! { "{}/oidc/v1/token", scope.workspace_origin() }, OAuthIssuer::token_endpoint);
        let mut form = vec![("client_id", scope.client_id())];
        form.extend_from_slice(fields);
        build! { HttpRequest {
            method: "POST".into(), url,
            headers: vec![HttpHeader::new("Content-Type", "application/x-www-form-urlencoded"), HttpHeader::new("Accept", "application/json")],
            body: Some(pkce::form_body(&form)),
        } }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::databricks::test_support::{
        ACCOUNT_ISSUER, REDIRECT, attempt_for, config, config_with, form_fields, url,
    };
    use crate::auth::testing::{
        APPS_DOMAIN, AZURE_WORKSPACE_DOMAIN, FixedEntropy, WORKSPACE_DOMAIN, header,
    };
    use crate::testing::{asserts, chk, eqs};
    use std::collections::BTreeMap;
    fn ws() -> String {
        fmt! { "https://dbc-123.cloud.{WORKSPACE_DOMAIN}" }
    }

    #[test]
    fn authorize_url_callback_and_token_request() {
        use DatabricksError as E;
        let entropy = FixedEntropy::counting();
        let raw =
            fmt! { "https://DBC-123.cloud.{WORKSPACE_DOMAIN}/omnigent/c/abc?o=123&view=chat" };
        let att = OAuthAttempt::new(&url(&raw), &config_with("client+&value"), &entropy).unwrap();
        let parsed = Url::parse(&att.authorization_url()).unwrap();
        let q: BTreeMap<_, _> = query::items(parsed.query().unwrap())
            .unwrap()
            .into_iter()
            .map(|i| (i.name, i.value.unwrap()))
            .collect();
        let second = attempt_for(&ws(), &entropy);
        let fail_rng = OAuthAttempt::new(&url(&ws()), &config(), &FixedEntropy::failing());
        let unbound =
            OAuthConfiguration::new("client", crate::auth::databricks::config::LOOPBACK_REDIRECT)
                .unwrap();
        for bad in [
            fmt! { "http://dbc-123.cloud.{WORKSPACE_DOMAIN}" },
            fmt! { "https://my-app.{APPS_DOMAIN}" },
            "https://databricks.com.example.org".into(),
            fmt! { "https://dbc-123.cloud.{WORKSPACE_DOMAIN}:8443" },
        ] {
            assert_eq!(
                OAuthAttempt::new(&url(&bad), &config(), &entropy),
                Err(E::InvalidWorkspace),
                "{bad}"
            );
        }
        let att2 = attempt_for(&ws(), &FixedEntropy::counting());
        let st = att2.state().expose().to_owned();
        let cb = |q: &str| att2.authorization_response(&url(&fmt! { "{REDIRECT}?{q}" }));
        let (ok, with_iss) = (
            cb(&fmt! { "state={st}&code=code%2Bvalue" }).unwrap(),
            cb(&fmt! { "state={st}&code=c&iss={}", pkce::percent_encode(ACCOUNT_ISSUER) }).unwrap(),
        );
        for bad in [
            fmt! { "https://example.org/mobile-redirect?state={st}&code=v" },
            fmt! { "{REDIRECT}?state=wrong&code=v" },
            fmt! { "{REDIRECT}?state={st}&code=v#frag" },
            fmt! { "{REDIRECT}?state={st}&code=a&code=b" },
            fmt! { "{REDIRECT}?state={st}&code=v&error=access_denied" },
            fmt! { "{REDIRECT}?error=access_denied" },
        ] {
            assert_eq!(
                att2.authorization_response(&url(&bad)),
                Err(E::InvalidCallback),
                "{bad}"
            );
        }
        let denied =
            cb(&fmt! { "state={st}&error=access_denied&error_description=secret" }).unwrap_err();
        let az = fmt! { "https://adb-123.{AZURE_WORKSPACE_DOMAIN}" };
        let az_att = OAuthAttempt::new(
            &url(&fmt! { "{az}/omnigent" }),
            &config_with("client+&value"),
            &FixedEntropy::counting(),
        )
        .unwrap();
        let req = az_att.token_request(&SecretString::new("code+/=& value"), None);
        let f = form_fields(&req);
        chk! { fail_rng => Err(E::RandomGenerationFailed(_)); }
        asserts! {
            !parsed.query().unwrap().contains('+'); !q.contains_key("view") && !q.contains_key("code_verifier");
            att.state() != second.state(); !format!("{att:?}").contains(att.verifier().expose());
            !denied.to_string().contains("secret"); !f.contains_key("client_secret"); !crate::auth::testing::body_text(&req).contains('+');
        }
        eqs! {
            (parsed.path(), q["client_id"].as_str(), q["o"].as_str()) => ("/oidc/v1/authorize", "client+&value", "123");
            q["code_challenge"] => pkce::code_challenge_s256(att.verifier().expose());
            OAuthAttempt::new(&url(&ws()), &unbound, &entropy).map(|_| ()) => Err(E::InvalidRedirectUrl);
            (ok.code.expose(), ok.issuer.as_str(), with_iss.issuer.as_str()) => ("code+value", fmt! { "{}/oidc", ws() }.as_str(), ACCOUNT_ISSUER);
            (cb(&fmt! { "state={st}&code=c&iss=https://example.com/oidc" }), denied) => (Err(E::InvalidIssuer), E::AuthorizationDenied);
            (req.url.as_str(), header(&req, "Authorization"), f["code"].as_str(), f["code_verifier"].as_str(), f["client_id"].as_str()) => (fmt! { "{az}/oidc/v1/token" }.as_str(), None, "code+/=& value", az_att.verifier().expose(), "client+&value");
        }
    }
}
