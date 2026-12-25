//! The OIDC browser-ticket sign-in (`/auth/cli-login` + `/auth/cli-poll`).

use serde_json::{Value, json};
use url::Url;

use super::accounts::{AccountCredential, credential_from_login};
use super::endpoint::ServerEndpoint;
use super::errors::HostedAuthError;
use super::mode::{
    AuthenticationMode, check_json_response, discovery_from_info_response, error_text, info_request,
};
use super::pkce::{CODE_CHALLENGE_METHOD, PkcePair};
use super::{EntropySource, SecretString};
use crate::http::{HttpHeader, HttpRequest, HttpResponse, HttpTransport};
use crate::macros::{build, fmt, lut, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    pub const CODE_VERIFIER_HEADER: &str = "X-Omnigent-Code-Verifier" => "Header carrying the PKCE verifier on a poll.";
    pub const POLL_INTERVAL_MS: u64 = 2_000 => "How often the host polls.";
    pub const DEFAULT_TICKET_LIFETIME_MS: u64 = 300_000 => "Default ticket lifetime when the server omits `expires_in`.";
    pub const UPGRADE_REQUIRED_TICKET: &str = "upgrade-required" => "Legacy sentinel ticket for an empty `cli-login` body.";
    const MAX_TICKET_LEN: usize = 512;
    const LOGIN_PATHS: [&str; 2] = ["/auth/login", "/auth/cli-consent"];
}

type LoginQuery = Vec<(&'static str, String)>;

pub_structs! {
    #[derive(Clone, PartialEq, Eq)] pub struct BrowserLogin {
        pub login_url: String, pub user_code: Option<String>, pub expires_at_ms: u64,
        pub started_at_ms: u64, ticket: SecretString, verifier: SecretString, base_url: String,
    }
}
impl std::fmt::Debug for BrowserLogin {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("BrowserLogin(redacted)")
    }
}
pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum PollStatus { Pending, Complete(AccountCredential) }
}

/// Discovers the mode and, only for OIDC, starts a browser ticket with a fresh PKCE pair.
/// # Errors
/// Unsupported authentication, entropy, upgrade-required, redirect, response, or transport errors.
#[allow(
    clippy::future_not_send,
    reason = "Send-ness follows the host transport; WASM transports are !Send by design"
)]
pub async fn begin_browser_login<T: HttpTransport>(
    transport: &T,
    endpoint: &ServerEndpoint,
    entropy: &dyn EntropySource,
    now_ms: u64,
) -> Result<BrowserLogin, HostedAuthError> {
    if endpoint.databricks_org_id().is_some() {
        return Err(HostedAuthError::UnsupportedAuthentication);
    }
    let response = transport.send(info_request(endpoint)?).await?;
    if discovery_from_info_response(endpoint, None, &response)?.mode != AuthenticationMode::Oidc {
        return Err(HostedAuthError::UnsupportedAuthentication);
    }
    let pkce = PkcePair::generate(entropy)?;
    let response = transport
        .send(ticket_request(endpoint, &pkce.challenge)?)
        .await?;
    browser_login_from_response(endpoint, &response, pkce.verifier, now_ms)
}

/// One poll of a started browser login.
/// # Errors
/// Redirect, expiry, rejection, credential, response, or transport errors.
#[allow(
    clippy::future_not_send,
    reason = "Send-ness follows the host transport; WASM transports are !Send by design"
)]
pub async fn poll_browser_login<T: HttpTransport>(
    transport: &T,
    endpoint: &ServerEndpoint,
    login: &BrowserLogin,
    now_ms: u64,
) -> Result<PollStatus, HostedAuthError> {
    let response = transport
        .send(poll_request(endpoint, login, now_ms)?)
        .await?;
    poll_status_from_response(login, &response)
}

fn trusted_login_path<'a>(
    login_url: &'a str,
    ticket: &str,
) -> Result<(&'a str, LoginQuery), HostedAuthError> {
    let refuse = || HostedAuthError::RedirectNotAllowed;
    if !login_url.starts_with('/') || login_url.starts_with("//") || login_url.contains('#') {
        return Err(refuse());
    }
    let (path, query) = login_url.split_once('?').unwrap_or((login_url, ""));
    if !LOGIN_PATHS.contains(&path) || query.is_empty() {
        return Err(refuse());
    }
    let parsed = Url::parse("https://login.invalid/")
        .and_then(|base| base.join(login_url))
        .map_err(|_| refuse())?;
    let (mut tickets, mut out) = (0, Vec::new());
    for (name, value) in parsed.query_pairs() {
        lut! { (name.as_ref(), value.as_ref());
            ("ticket", v) if v == ticket => tickets += 1;
            ("reauth", "1") if !out.iter().any(|(n, _)| *n == "reauth") => out.push(("reauth", "1".to_owned()));
            _ => return Err(refuse());
        }
    }
    if tickets != 1 {
        return Err(refuse());
    }
    out.insert(0, ("ticket", ticket.to_owned()));
    Ok((path, out))
}

methods! {
    /// `POST /auth/cli-login` with the S256 challenge.
    /// # Errors
    /// See [`ServerEndpoint::request_with`].
    pub fn ticket_request(endpoint: &ServerEndpoint, challenge: &str) -> Result<HttpRequest, HostedAuthError> {
        let mut req = endpoint.request_with("POST", "/auth/cli-login", &[], "application/json", None)?;
        req.headers.push(HttpHeader::new("Content-Type", "application/json"));
        req.body = Some(json!({"code_challenge": challenge, "code_challenge_method": CODE_CHALLENGE_METHOD}).to_string().into_bytes());
        Ok(req)
    }
    /// Validates the `cli-login` answer and maps its login path through the mount.
    /// # Errors
    /// See [`begin_browser_login`].
    pub fn browser_login_from_response(endpoint: &ServerEndpoint, response: &HttpResponse, verifier: SecretString, now_ms: u64) -> Result<BrowserLogin, HostedAuthError> {
        check_json_response(response, false)?;
        let body: Value = serde_json::from_slice(&response.body).map_err(|e| HostedAuthError::MalformedResponse { detail: fmt! { "/auth/cli-login: {e}" } })?;
        let ticket = body.get("ticket").and_then(Value::as_str).ok_or_else(|| HostedAuthError::MalformedResponse { detail: "/auth/cli-login has no ticket".into() })?;
        let login_url = body.get("login_url").and_then(Value::as_str).unwrap_or_default();
        if ticket == UPGRADE_REQUIRED_TICKET || login_url == "/auth/cli-upgrade" {
            return Err(HostedAuthError::LoginUpgradeRequired { message: body.get("error").and_then(Value::as_str).map(str::to_owned) });
        }
        if !is_valid_ticket(ticket) { return Err(HostedAuthError::RedirectNotAllowed); }
        let (path, query) = trusted_login_path(login_url, ticket)?;
        let q: Vec<(&str, &str)> = query.iter().map(|(k, v)| (*k, v.as_str())).collect();
        let lifetime_ms = body.get("expires_in").and_then(Value::as_f64).filter(|s| s.is_finite() && *s > 0.0).map_or(DEFAULT_TICKET_LIFETIME_MS, super::accounts::seconds_to_ms);
        Ok(build! { BrowserLogin {
            login_url: endpoint.url(path, &q)?,
            user_code: body.get("user_code").and_then(Value::as_str).map(str::to_owned),
            expires_at_ms: now_ms.saturating_add(lifetime_ms), started_at_ms: now_ms,
            ticket: SecretString::new(ticket), verifier, base_url: endpoint.base_url().to_owned(),
        } })
    }
    fn is_valid_ticket(ticket: &str) -> bool {
        !ticket.is_empty() && ticket.len() <= MAX_TICKET_LEN && ticket.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    }
    /// `GET /auth/cli-poll?ticket=<t>` with the verifier header.
    /// # Errors
    /// See [`poll_browser_login`].
    pub fn poll_request(endpoint: &ServerEndpoint, login: &BrowserLogin, now_ms: u64) -> Result<HttpRequest, HostedAuthError> {
        if login.base_url != endpoint.base_url() { return Err(HostedAuthError::RedirectNotAllowed); }
        if login.expires_at_ms <= now_ms { return Err(HostedAuthError::BrowserLoginExpired { reason: None }); }
        let mut req = endpoint.request("/auth/cli-poll", &[("ticket", login.ticket.expose())], None)?;
        req.headers.push(HttpHeader::new(CODE_VERIFIER_HEADER, login.verifier.expose()));
        Ok(req)
    }
    /// Maps a poll response.
    /// # Errors
    /// See [`poll_browser_login`].
    pub fn poll_status_from_response(login: &BrowserLogin, response: &HttpResponse) -> Result<PollStatus, HostedAuthError> {
        lut! { response.status;
            202 => return Ok(PollStatus::Pending);
            410 => return Err(HostedAuthError::BrowserLoginExpired { reason: error_text(&response.body) });
            status @ (400 | 403) => return Err(HostedAuthError::BrowserLoginRejected { status, reason: error_text(&response.body) });
            _ => {};
        }
        check_json_response(response, false)?;
        credential_from_login(&response.body, login.started_at_ms).map(PollStatus::Complete)
    }
    #[must_use] pub const fn should_keep_polling(error: &HostedAuthError) -> bool => "Whether polling should continue after `error`." {
        lut! { error; HostedAuthError::Transport(_) => true; HostedAuthError::HttpStatus { status } => *status >= 500; _ => false; }
    }
    #[must_use] pub fn is_jwt_shaped(token: &str) -> bool => "Whether `token` has three non-empty base64url parts." {
        let parts: Vec<&str> = token.split('.').collect();
        parts.len() == 3 && parts.iter().all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_'))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::pkce::code_challenge_s256;
    use crate::auth::testing::{FixedEntropy, ScriptedTransport, body_text, header, response};
    use crate::testing::{asserts, eqs};
    use futures::executor::block_on;
    const NOW: u64 = 1_700_000_000_000;
    const OIDC_INFO: &str =
        r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/login"}"#;
    fn ep() -> ServerEndpoint {
        ServerEndpoint::new("https://127.0.0.1:8443/api/2.0/omnigent").unwrap()
    }

    #[test]
    fn pkce_ticket_polling_validation_and_retry_policy() {
        use HostedAuthError as E;
        let t = ScriptedTransport::new();
        t.json(200, OIDC_INFO)
            .json(
                200,
                r#"{"ticket":"t1","login_url":"/auth/login?ticket=t1&reauth=1"}"#,
            )
            .json(202, r#"{"status":"pending"}"#)
            .json(
                200,
                r#"{"token":"tok","user_id":"alice","expires_in":3600,"refresh_token":"r1"}"#,
            );
        let login = block_on(begin_browser_login(
            &t,
            &ep(),
            &FixedEntropy::counting(),
            NOW,
        ))
        .unwrap();
        let ch = serde_json::from_str::<Value>(&body_text(&t.take()[1])).unwrap()["code_challenge"]
            .as_str()
            .unwrap()
            .to_owned();
        assert_eq!(
            block_on(poll_browser_login(&t, &ep(), &login, NOW + 1)),
            Ok(PollStatus::Pending)
        );
        let verifier_ch = code_challenge_s256(header(&t.take()[0], CODE_VERIFIER_HEADER).unwrap());
        let PollStatus::Complete(cred) =
            block_on(poll_browser_login(&t, &ep(), &login, NOW + 2)).unwrap()
        else {
            panic!("cred")
        };
        for bad in [
            "https://other.invalid/auth/login?ticket=t1",
            "/auth/login?ticket=t1&return_to=x",
            "/auth/login?ticket=t1#f",
        ] {
            let body = json!({"ticket": "t1", "login_url": bad}).to_string();
            assert_eq!(
                browser_login_from_response(
                    &ep(),
                    &response(200, "application/json", &body),
                    SecretString::new("v"),
                    NOW
                ),
                Err(E::RedirectNotAllowed),
                "{bad}"
            );
        }
        let up = browser_login_from_response(
            &ep(),
            &response(
                200,
                "application/json",
                r#"{"ticket":"upgrade-required","login_url":"/auth/cli-upgrade","error":"Update"}"#,
            ),
            SecretString::new("v"),
            NOW,
        );
        asserts! { !format!("{login:?}").contains("t1"); is_jwt_shaped("aaa.bbb.ccc"); !is_jwt_shaped("aaa.bbb.ccc; Domain=x"); should_keep_polling(&E::HttpStatus { status: 502 }); !should_keep_polling(&E::BrowserLoginExpired { reason: None }); }
        eqs! {
            verifier_ch => ch; (cred.user_id.as_str(), cred.expires_at_ms) => ("alice", NOW + 3_600_000);
            block_on(poll_browser_login(&t, &ep(), &login, login.expires_at_ms)) => Err(E::BrowserLoginExpired { reason: None });
            up => Err(E::LoginUpgradeRequired { message: Some("Update".into()) });
        }
    }
}
