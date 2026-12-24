//! Creating an accounts-mode account.
//!
//! The first administrator uses `POST /auth/setup`, open only while the server has no password
//! account; an invited user uses `POST /auth/register` with the token from the admin's invite
//! link. Both answer like `POST /auth/login` (`{token, expires_in, user: {id}}`), decoded by
//! [`super::accounts::credential_from_login`].

use serde_json::json;
use url::Url;

use super::SecretString;
use super::endpoint::ServerEndpoint;
use super::errors::HostedAuthError;
use super::mode::{check_json_response, error_text};
use crate::http::{HttpHeader, HttpRequest, HttpResponse};

/// The account to create.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AccountCreation {
    /// The first administrator, on a server that reported `needs_setup`.
    FirstAdmin,
    /// An invited user, with the invite token.
    Invited {
        /// The token from the invite link (`/register?invite=<token>`).
        invite: String,
    },
}

/// `POST /auth/setup` or `POST /auth/register` with the JSON body the server expects.
///
/// # Errors
///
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

/// Checks a creation response. The server refuses with `400` (an invalid username or invite) or
/// `409` (the name is taken, or setup already happened) and an `error` text the user should see.
///
/// # Errors
///
/// [`HostedAuthError::AccountRefused`] for `400` and `409`, otherwise those of
/// [`check_json_response`].
pub fn check_creation_response(response: &HttpResponse) -> Result<(), HostedAuthError> {
    if matches!(response.status, 400 | 409) {
        return Err(HostedAuthError::AccountRefused {
            status: response.status,
            reason: error_text(&response.body),
        });
    }
    check_json_response(response, false)
}

/// The invite token in what the user pasted: an invite link (`…/register?invite=<token>`) or the
/// bare token. `None` when it is neither.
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

/// The server mints `secrets.token_urlsafe(32)` and accepts up to 128 characters.
fn is_token(text: &str) -> bool {
    (1..=128).contains(&text.len())
        && text
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_')
}

#[cfg(test)]
mod tests {
    use serde_json::Value;

    use super::*;
    use crate::auth::accounts::credential_from_login;
    use crate::auth::testing::{body_text, header};

    fn response(status: u16, body: &str) -> HttpResponse {
        HttpResponse {
            status,
            headers: vec![HttpHeader::new("Content-Type", "application/json")],
            body: body.as_bytes().to_vec(),
        }
    }

    #[test]
    fn setup_and_register_requests_responses_and_invite_tokens() {
        let ep = ServerEndpoint::new("https://h.example.com/omnigent").unwrap();
        let setup = creation_request(
            &ep,
            &AccountCreation::FirstAdmin,
            "admin",
            &SecretString::new("pw"),
        )
        .unwrap();
        assert_eq!(setup.url, "https://h.example.com/omnigent/auth/setup");
        assert_eq!(header(&setup, "Authorization"), None);
        assert_eq!(
            serde_json::from_str::<Value>(&body_text(&setup)).unwrap(),
            json!({"username": "admin", "password": "pw"})
        );

        let invite = creation_request(
            &ep,
            &AccountCreation::Invited {
                invite: "abc_1".into(),
            },
            "bob",
            &SecretString::new("pw"),
        )
        .unwrap();
        assert_eq!(invite.url, "https://h.example.com/omnigent/auth/register");
        assert_eq!(
            serde_json::from_str::<Value>(&body_text(&invite)).unwrap(),
            json!({"invite": "abc_1", "username": "bob", "password": "pw"})
        );

        let ok = response(
            200,
            r#"{"token":"tok","expires_in":60,"user":{"id":"admin"}}"#,
        );
        check_creation_response(&ok).unwrap();
        assert_eq!(
            credential_from_login(&ok.body, 1_000)
                .unwrap()
                .expires_at_ms,
            61_000
        );
        assert_eq!(
            check_creation_response(&response(409, r#"{"error":"taken"}"#)),
            Err(HostedAuthError::AccountRefused {
                status: 409,
                reason: Some("taken".into())
            })
        );
        assert_eq!(
            check_creation_response(&response(500, "{}")),
            Err(HostedAuthError::HttpStatus { status: 500 })
        );

        let token = "Zm9v_YmFy-0123456789abcdefghijklmnopqrstuvw";
        assert_eq!(
            invite_token(&format!("  {token}\n")).as_deref(),
            Some(token)
        );
        assert_eq!(
            invite_token(&format!(
                "https://h.example.com/omnigent/register?invite={token}"
            ))
            .as_deref(),
            Some(token)
        );
        for bad in [
            "",
            "https://h.example.com/register",
            "javascript:alert(1)?invite=abc",
            "not a token",
            &"a".repeat(129),
        ] {
            assert_eq!(invite_token(bad), None, "{bad:?}");
        }
    }
}
