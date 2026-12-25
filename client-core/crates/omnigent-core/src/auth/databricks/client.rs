//! Token exchange and refresh over the host transport.

use super::attempt::{AuthorizationResponse, OAuthAttempt, token_request};
use super::error::DatabricksError;
use super::issuer::OAuthIssuer;
use super::scope::CredentialScope;
use super::tokens::{DatabricksTokens, tokens_from_response};
use crate::auth::SecretString;
use crate::http::{HttpRequest, HttpResponse, HttpTransport};
use crate::macros::methods;

methods! {
    #[must_use] pub fn refresh_request(scope: &CredentialScope, refresh_token: &SecretString, issuer: Option<&OAuthIssuer>) -> HttpRequest => "`grant_type=refresh_token` request for `scope`." {
        token_request(scope, &[("grant_type", "refresh_token"), ("refresh_token", refresh_token.expose())], issuer)
    }
    /// Maps a token-endpoint response.
    /// # Errors
    /// [`DatabricksError::InvalidRefreshGrant`], [`DatabricksError::TokenExchangeFailed`], or [`tokens_from_response`].
    pub fn tokens_from_token_response(response: &HttpResponse, requested_at_ms: u64, previous_refresh_token: Option<&SecretString>, issuer: Option<OAuthIssuer>) -> Result<DatabricksTokens, DatabricksError> {
        if previous_refresh_token.is_some() && response.status == 400 && is_invalid_grant(&response.body) { return Err(DatabricksError::InvalidRefreshGrant); }
        if response.status != 200 { return Err(DatabricksError::TokenExchangeFailed { status: response.status }); }
        tokens_from_response(&response.body, requested_at_ms, previous_refresh_token, issuer)
    }
    fn is_invalid_grant(body: &[u8]) -> bool {
        serde_json::from_slice::<serde_json::Value>(body).ok()
            .and_then(|v| v.get("error").and_then(serde_json::Value::as_str).map(|e| e == "invalid_grant"))
            .unwrap_or(false)
    }
}

/// Sends Databricks token requests through a host transport.
#[derive(Debug)]
pub struct OAuthClient<'a, T> {
    transport: &'a T,
}

impl<'a, T: HttpTransport> OAuthClient<'a, T> {
    methods! {
        pub const fn new(transport: &'a T) -> Self => "A client sending through `transport`." { Self { transport } }
        /// Confirms the callback's issuer through discovery, then exchanges the code.
        /// # Errors
        /// Discovery, transport, or token-response errors.
        #[allow(clippy::future_not_send, reason = "Send-ness follows the host transport; WASM transports are !Send by design")]
        pub async fn exchange(&self, attempt: &OAuthAttempt, authorization: &AuthorizationResponse, now_ms: u64) -> Result<DatabricksTokens, DatabricksError> {
            let issuer = &authorization.issuer;
            issuer.validate_discovery(&self.send(issuer.discovery_request()).await?)?;
            let resp = self.send(attempt.token_request(&authorization.code, Some(issuer))).await?;
            tokens_from_token_response(&resp, now_ms, None, Some(issuer.clone()))
        }
        /// Refreshes `refresh_token` for `scope`.
        /// # Errors
        /// Transport or token-response errors.
        #[allow(clippy::future_not_send, reason = "Send-ness follows the host transport; WASM transports are !Send by design")]
        pub async fn refresh(&self, scope: &CredentialScope, refresh_token: &SecretString, issuer: Option<&OAuthIssuer>, now_ms: u64) -> Result<DatabricksTokens, DatabricksError> {
            let resp = self.send(refresh_request(scope, refresh_token, issuer)).await?;
            tokens_from_token_response(&resp, now_ms, Some(refresh_token), issuer.cloned())
        }
        #[allow(clippy::future_not_send, reason = "Send-ness follows the host transport; WASM transports are !Send by design")]
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, DatabricksError> {
            self.transport.send(request).await.map_err(DatabricksError::from_transport)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::databricks::test_support::{
        ACCOUNT_ISSUER, TOKEN_BODY, attempt_for, discovery_body, form_fields, url,
    };
    use crate::auth::testing::{
        FixedEntropy, ScriptedTransport, WORKSPACE_DOMAIN, header, response,
    };
    use crate::http::TransportError;
    use crate::testing::{eqs, for_cases};
    use futures::executor::block_on;
    fn ws() -> String {
        format!("https://test-workspace.cloud.{WORKSPACE_DOMAIN}")
    }
    fn exchange(t: &ScriptedTransport) -> Result<DatabricksTokens, DatabricksError> {
        let att = attempt_for(&ws(), &FixedEntropy::counting());
        let auth = att
            .authorization_response(&url(&format!(
                "https://login.databricks.com/mobile-redirect?state={}&code=code",
                att.state().expose()
            )))
            .unwrap();
        block_on(OAuthClient::new(t).exchange(&att, &auth, 1_000))
    }

    #[test]
    fn exchange_refresh_and_error_handling() {
        use DatabricksError as E;
        let (att, issuer, t) = (
            attempt_for(&ws(), &FixedEntropy::counting()),
            OAuthIssuer::parse(ACCOUNT_ISSUER).unwrap(),
            ScriptedTransport::new(),
        );
        let auth = AuthorizationResponse {
            code: SecretString::new("c"),
            issuer: issuer.clone(),
        };
        t.json(200, &discovery_body(ACCOUNT_ISSUER))
            .json(200, TOKEN_BODY)
            .json(200, TOKEN_BODY);
        let client = OAuthClient::new(&t);
        let tok = block_on(client.exchange(&att, &auth, 1_000)).unwrap();
        let refd = block_on(client.refresh(
            att.scope(),
            &SecretString::new("old+/=&r"),
            tok.issuer.as_ref(),
            0,
        ))
        .unwrap();
        let reqs = t.take();
        for r in &reqs {
            assert!(
                header(r, "Authorization").is_none()
                    && header(r, "Cookie").is_none()
                    && r.url.starts_with(ACCOUNT_ISSUER)
            );
        }
        let disc = discovery_body(&format!("{}/oidc", ws()));
        t.json(200, &disc).json(401, "sensitive");
        let e401 = exchange(&t).unwrap_err();
        t.take();
        t.json(200, &disc).push(Ok(HttpResponse {
            status: 307,
            headers: vec![crate::http::HttpHeader::new(
                "Location",
                "https://example.org/token",
            )],
            body: Vec::new(),
        }));
        let (e307, n307) = (exchange(&t), t.take().len());
        t.json(
            200,
            r#"{"issuer":"https://example.org/oidc","token_endpoint":"https://example.org/token"}"#,
        );
        let (ebad, nbad) = (exchange(&t), t.take().len());
        t.json(200, &disc).fail(TransportError::Cancelled);
        let ecanc = exchange(&t);
        let scope = att.scope().clone();
        for_cases! { (st, body, want) in {
            (400, r#"{"error":"invalid_grant","error_description":"private"}"#, E::InvalidRefreshGrant);
            (400, r#"{"error":"invalid_client"}"#, E::TokenExchangeFailed { status: 400 });
            (500, r#"{"error":"invalid_grant"}"#, E::TokenExchangeFailed { status: 500 });
            (400, "not json", E::TokenExchangeFailed { status: 400 });
        } {
            let ts = ScriptedTransport::new();
            ts.json(st, body);
            let err = block_on(OAuthClient::new(&ts).refresh(&scope, &SecretString::new("r"), None, 0)).unwrap_err();
            assert!(err == want && !err.to_string().contains("private"), "{st} {body}");
        }}
        assert!(!format!("{e401:?} {e401}").contains("sensitive"));
        eqs! {
            (tok.access_token.expose(), tok.expires_at_ms, tok.issuer.as_ref(), refd.issuer.as_ref()) => ("opaque-access", 121_000, Some(&issuer), Some(&issuer));
            (form_fields(&reqs[2])["refresh_token"].as_str(), e401) => ("old+/=&r", E::TokenExchangeFailed { status: 401 });
            (e307, n307, ebad, nbad, ecanc) => (Err(E::TokenExchangeFailed { status: 307 }), 2, Err(E::InvalidDiscovery), 1, Err(E::Cancelled));
            tokens_from_token_response(&response(400, "application/json", r#"{"error":"invalid_grant"}"#), 0, None, None) => Err(E::TokenExchangeFailed { status: 400 });
        }
    }
}
