//! Token exchange and refresh over the host transport. Port of the request half of
//! `web/ios/Omnigent/DatabricksOAuthClient.swift`.
//!
//! Every request is credential-free apart from the form body: the host transport must not add
//! cookies, cached credentials or caching, and must not follow redirects (an authorization code
//! or verifier must never be forwarded through a redirect). A 3xx therefore arrives here as a
//! response and fails like any other non-200 status.

use super::attempt::{AuthorizationResponse, OAuthAttempt, token_request};
use super::error::DatabricksError;
use super::issuer::OAuthIssuer;
use super::scope::CredentialScope;
use super::tokens::{DatabricksTokens, tokens_from_response};
use crate::auth::SecretString;
use crate::http::{HttpRequest, HttpResponse, HttpTransport};

/// The refresh-token request for `scope`: `grant_type=refresh_token` to the issuer's token
/// endpoint (or the legacy workspace endpoint when the bundle has no issuer).
#[must_use]
pub fn refresh_request(
    scope: &CredentialScope,
    refresh_token: &SecretString,
    issuer: Option<&OAuthIssuer>,
) -> HttpRequest {
    token_request(
        scope,
        &[
            ("grant_type", "refresh_token"),
            ("refresh_token", refresh_token.expose()),
        ],
        issuer,
    )
}

/// Maps a token-endpoint response.
///
/// For a refresh (`previous_refresh_token` set), only HTTP 400 with a JSON `error` of
/// `invalid_grant` means the grant is gone. Every other non-200 status is
/// [`DatabricksError::TokenExchangeFailed`], with the body discarded.
///
/// # Errors
///
/// [`DatabricksError::InvalidRefreshGrant`], [`DatabricksError::TokenExchangeFailed`], or the
/// decoding errors of [`tokens_from_response`].
pub fn tokens_from_token_response(
    response: &HttpResponse,
    requested_at_ms: u64,
    previous_refresh_token: Option<&SecretString>,
    issuer: Option<OAuthIssuer>,
) -> Result<DatabricksTokens, DatabricksError> {
    if previous_refresh_token.is_some()
        && response.status == 400
        && is_invalid_grant(&response.body)
    {
        return Err(DatabricksError::InvalidRefreshGrant);
    }
    if response.status != 200 {
        return Err(DatabricksError::TokenExchangeFailed {
            status: response.status,
        });
    }
    tokens_from_response(
        &response.body,
        requested_at_ms,
        previous_refresh_token,
        issuer,
    )
}

fn is_invalid_grant(body: &[u8]) -> bool {
    serde_json::from_slice::<serde_json::Value>(body)
        .ok()
        .and_then(|value| {
            value
                .get("error")
                .and_then(serde_json::Value::as_str)
                .map(|error| error == "invalid_grant")
        })
        .unwrap_or(false)
}

/// Sends Databricks token requests through a host transport.
#[derive(Debug)]
pub struct OAuthClient<'a, T> {
    transport: &'a T,
}

impl<'a, T: HttpTransport> OAuthClient<'a, T> {
    /// A client that sends through `transport`.
    pub const fn new(transport: &'a T) -> Self {
        Self { transport }
    }

    /// Confirms the callback's issuer through discovery, then exchanges the code at that issuer's
    /// token endpoint. The returned bundle records the issuer.
    ///
    /// `now_ms` is read before the requests; the expiry counts from it.
    ///
    /// # Errors
    ///
    /// [`DatabricksError::InvalidDiscovery`] (and no token request is made) when discovery does
    /// not confirm the issuer; [`DatabricksError::NetworkUnavailable`] or
    /// [`DatabricksError::Cancelled`] from the transport; then see
    /// [`tokens_from_token_response`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn exchange(
        &self,
        attempt: &OAuthAttempt,
        authorization: &AuthorizationResponse,
        now_ms: u64,
    ) -> Result<DatabricksTokens, DatabricksError> {
        let issuer = &authorization.issuer;
        let discovery = self.send(issuer.discovery_request()).await?;
        issuer.validate_discovery(&discovery)?;
        let response = self
            .send(attempt.token_request(&authorization.code, Some(issuer)))
            .await?;
        tokens_from_token_response(&response, now_ms, None, Some(issuer.clone()))
    }

    /// Refreshes `refresh_token` for `scope` at `issuer` (or the legacy workspace endpoint).
    /// The new bundle keeps `issuer`, and keeps `refresh_token` when the response omits one.
    ///
    /// # Errors
    ///
    /// [`DatabricksError::NetworkUnavailable`] or [`DatabricksError::Cancelled`] from the
    /// transport, then see [`tokens_from_token_response`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn refresh(
        &self,
        scope: &CredentialScope,
        refresh_token: &SecretString,
        issuer: Option<&OAuthIssuer>,
        now_ms: u64,
    ) -> Result<DatabricksTokens, DatabricksError> {
        let response = self
            .send(refresh_request(scope, refresh_token, issuer))
            .await?;
        tokens_from_token_response(&response, now_ms, Some(refresh_token), issuer.cloned())
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn send(&self, request: HttpRequest) -> Result<HttpResponse, DatabricksError> {
        self.transport
            .send(request)
            .await
            .map_err(DatabricksError::from_transport)
    }
}

#[cfg(test)]
mod tests {
    use futures::executor::block_on;

    use super::*;
    use crate::auth::databricks::test_support::{
        ACCOUNT_ISSUER, TOKEN_BODY, attempt_for, discovery_body, form_fields, url,
    };
    use crate::auth::testing::{
        FixedEntropy, ScriptedTransport, WORKSPACE_DOMAIN, header, response,
    };
    use crate::http::TransportError;

    fn ws() -> String {
        format!("https://test-workspace.cloud.{WORKSPACE_DOMAIN}")
    }

    fn exchange(t: &ScriptedTransport) -> Result<DatabricksTokens, DatabricksError> {
        let att = attempt_for(&ws(), &FixedEntropy::counting());
        let st = att.state().expose();
        let cb = format!("https://login.databricks.com/mobile-redirect?state={st}&code=code");
        let auth = att.authorization_response(&url(&cb)).unwrap();
        block_on(OAuthClient::new(t).exchange(&att, &auth, 1_000))
    }

    #[test]
    fn exchange_refresh_and_error_sanitization() {
        use DatabricksError as E;

        let att = attempt_for(&ws(), &FixedEntropy::counting());
        let issuer = OAuthIssuer::parse(ACCOUNT_ISSUER).unwrap();
        let auth = AuthorizationResponse {
            code: SecretString::new("c"),
            issuer: issuer.clone(),
        };
        let t = ScriptedTransport::new();
        t.json(200, &discovery_body(ACCOUNT_ISSUER))
            .json(200, TOKEN_BODY)
            .json(200, TOKEN_BODY);
        let client = OAuthClient::new(&t);
        let tok = block_on(client.exchange(&att, &auth, 1_000)).unwrap();
        assert_eq!(
            (tok.access_token.expose(), tok.expires_at_ms),
            ("opaque-access", 121_000)
        );
        assert_eq!(tok.issuer.as_ref(), Some(&issuer));
        let old = SecretString::new("old+/=&r");
        let refd = block_on(client.refresh(att.scope(), &old, tok.issuer.as_ref(), 0)).unwrap();
        assert_eq!(refd.issuer.as_ref(), Some(&issuer));
        let reqs = t.take();
        for r in &reqs {
            assert_eq!(
                (header(r, "Authorization"), header(r, "Cookie")),
                (None, None)
            );
            assert!(r.url.starts_with(ACCOUNT_ISSUER));
        }
        assert_eq!(form_fields(&reqs[2])["refresh_token"], "old+/=&r");

        let disc = discovery_body(&format!("{}/oidc", ws()));
        t.json(200, &disc).json(401, "sensitive");
        let err = exchange(&t).unwrap_err();
        assert_eq!(err, E::TokenExchangeFailed { status: 401 });
        assert!(!format!("{err:?} {err}").contains("sensitive"));
        t.take();

        let loc = crate::http::HttpHeader::new("Location", "https://example.org/token");
        t.json(200, &disc).push(Ok(HttpResponse {
            status: 307,
            headers: vec![loc],
            body: Vec::new(),
        }));
        assert_eq!(exchange(&t), Err(E::TokenExchangeFailed { status: 307 }));
        assert_eq!(t.take().len(), 2);
        let bad_disc =
            r#"{"issuer":"https://example.org/oidc","token_endpoint":"https://example.org/token"}"#;
        t.json(200, bad_disc);
        assert_eq!(
            (exchange(&t), t.take().len()),
            (Err(E::InvalidDiscovery), 1)
        );
        t.json(200, &disc).fail(TransportError::Cancelled);
        assert_eq!(exchange(&t), Err(E::Cancelled));
    }

    #[test]
    fn refresh_invalidates_only_on_400_invalid_grant() {
        use DatabricksError as E;

        let scope = attempt_for(&ws(), &FixedEntropy::counting())
            .scope()
            .clone();
        for (st, body, want) in [
            (
                400,
                r#"{"error":"invalid_grant","error_description":"private"}"#,
                E::InvalidRefreshGrant,
            ),
            (
                400,
                r#"{"error":"invalid_client"}"#,
                E::TokenExchangeFailed { status: 400 },
            ),
            (
                500,
                r#"{"error":"invalid_grant"}"#,
                E::TokenExchangeFailed { status: 500 },
            ),
            (400, "not json", E::TokenExchangeFailed { status: 400 }),
        ] {
            let t = ScriptedTransport::new();
            t.json(st, body);
            let client = OAuthClient::new(&t);
            let refresh = SecretString::new("r");
            let err = block_on(client.refresh(&scope, &refresh, None, 0)).unwrap_err();
            assert!(
                err == want && !err.to_string().contains("private"),
                "{st} {body}"
            );
        }
        let resp = response(400, "application/json", r#"{"error":"invalid_grant"}"#);
        let res = tokens_from_token_response(&resp, 0, None, None);
        assert_eq!(res, Err(E::TokenExchangeFailed { status: 400 }));
    }
}
