//! Creating an accounts-mode account.

use serde_json::json;
use url::Url;

use super::SecretString;
use super::endpoint::ServerEndpoint;
use super::errors::HostedAuthError;
use super::mode::{check_json_response, error_text};
use crate::http::{HttpHeader, HttpRequest, HttpResponse};
use crate::macros::pub_enums;

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum AccountCreation { FirstAdmin, Invited { invite: String } }
}

/// `POST /auth/setup` or `POST /auth/register` with the JSON body the server expects.
/// # Errors
/// See [`ServerEndpoint::request_with`].
pub fn creation_request(
    endpoint: &ServerEndpoint,
    creation: &AccountCreation,
    username: &str,
    password: &SecretString,
) -> Result<HttpRequest, HostedAuthError> {
    let (path, body) = match creation {
        AccountCreation::FirstAdmin => (
            "/auth/setup",
            json!({"username": username, "password": password.expose()}),
        ),
        AccountCreation::Invited { invite } => (
            "/auth/register",
            json!({"invite": invite, "username": username, "password": password.expose()}),
        ),
    };
    let mut request = endpoint.request_with("POST", path, &[], "application/json", None)?;
    request
        .headers
        .push(HttpHeader::new("Content-Type", "application/json"));
    request.body = Some(body.to_string().into_bytes());
    Ok(request)
}

/// Checks a creation response.
/// # Errors
/// [`HostedAuthError::AccountRefused`] for `400` and `409`, otherwise those of [`check_json_response`].
pub fn check_creation_response(response: &HttpResponse) -> Result<(), HostedAuthError> {
    if matches!(response.status, 400 | 409) {
        return Err(HostedAuthError::AccountRefused {
            status: response.status,
            reason: error_text(&response.body),
        });
    }
    check_json_response(response, false)
}

/// The invite token in what the user pasted: an invite link (`…/register?invite=<token>`) or the bare token.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "invite_token_from_link"))]
pub fn invite_token(text: &str) -> Option<String> {
    let trimmed = text.trim();
    if is_token(trimmed) {
        return Some(trimmed.to_owned());
    }
    let url = Url::parse(trimmed).ok()?;
    if !matches!(url.scheme(), "http" | "https") {
        return None;
    }
    url.query_pairs()
        .find(|(name, _)| name == "invite")
        .map(|(_, value)| value.into_owned())
        .filter(|token| is_token(token))
}

fn is_token(text: &str) -> bool {
    (1..=128).contains(&text.len())
        && text
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_')
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::{
        accounts::credential_from_login,
        testing::{body_text, header},
    };
    use crate::testing::eqs;
    use serde_json::Value;

    #[test]
    fn setup_and_register_requests_responses_and_invite_tokens() {
        let resp = |status, body: &str| HttpResponse {
            status,
            headers: vec![HttpHeader::new("Content-Type", "application/json")],
            body: body.as_bytes().to_vec(),
        };
        let ep = ServerEndpoint::new("https://h.example.com/omnigent").unwrap();
        let pw = SecretString::new("pw");
        let setup = creation_request(&ep, &AccountCreation::FirstAdmin, "admin", &pw).unwrap();
        let reg = creation_request(
            &ep,
            &AccountCreation::Invited {
                invite: "abc_1".into(),
            },
            "bob",
            &pw,
        )
        .unwrap();
        let ok = resp(
            200,
            r#"{"token":"tok","expires_in":60,"user":{"id":"admin"}}"#,
        );
        check_creation_response(&ok).unwrap();
        let tok = "Zm9v_YmFy-0123456789abcdefghijklmnopqrstuvw";
        eqs! {
            setup.url => "https://h.example.com/omnigent/auth/setup";
            header(&setup, "Authorization") => None;
            serde_json::from_str::<Value>(&body_text(&setup)).unwrap() => json!({"username": "admin", "password": "pw"});
            reg.url => "https://h.example.com/omnigent/auth/register";
            serde_json::from_str::<Value>(&body_text(&reg)).unwrap() => json!({"invite": "abc_1", "username": "bob", "password": "pw"});
            credential_from_login(&ok.body, 1_000).unwrap().expires_at_ms => 61_000;
            check_creation_response(&resp(409, r#"{"error":"taken"}"#)) => Err(HostedAuthError::AccountRefused { status: 409, reason: Some("taken".into()) });
            check_creation_response(&resp(500, "{}")) => Err(HostedAuthError::HttpStatus { status: 500 });
            invite_token(&format!("  {tok}\n")).as_deref() => Some(tok);
            invite_token(&format!("https://h.example.com/omnigent/register?invite={tok}")).as_deref() => Some(tok);
        }
        let too_long = "a".repeat(129);
        for bad in [
            "",
            "https://h.example.com/register",
            "javascript:alert(1)?invite=abc",
            "not a token",
            &too_long,
        ] {
            assert_eq!(invite_token(bad), None, "{bad:?}");
        }
    }
}
