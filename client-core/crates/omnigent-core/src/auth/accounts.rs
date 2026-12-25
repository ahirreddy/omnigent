//! Accounts-mode bearer sign-in and the saved bearer credential.

use serde_json::{Map, Value, json};

use super::endpoint::{ServerEndpoint, ServerIdentityScope, validate_bearer};
use super::errors::HostedAuthError;
use super::mode::{
    AuthenticationMode, check_json_response, discovery_from_info_response, info_request,
};
use super::{SecretString, SecureStore, SecureStoreKey};
use crate::http::{HttpHeader, HttpRequest, HttpTransport};
use crate::macros::pub_structs;

pub_structs! {
    /// A bearer credential for one account on one server. `Debug` is redacted.
    #[derive(Clone, PartialEq, Eq)]
    pub struct AccountCredential {
        pub token: SecretString => "The bearer token.",
        pub user_id: String => "The server's user id.",
        pub expires_at_ms: u64 => "When the token stops working, in ms since the Unix epoch.",
        pub refresh_token: Option<SecretString> => "A refresh grant, when the server issued one.",
    }
}

impl std::fmt::Debug for AccountCredential {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("AccountCredential(redacted)")
    }
}

/// Options for [`login`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct AccountLoginOptions {
    /// Ask the server for a refresh grant (`issue_refresh`), as unattended clients do.
    pub issue_refresh: bool,
}

/// Discovers the server's mode and, only for accounts mode, signs in with a password.
/// # Errors
/// [`HostedAuthError::UnsupportedAuthentication`] outside accounts mode, the discovery and response errors of [`check_json_response`], [`HostedAuthError::MalformedResponse`] for a body without a usable token, user id and expiry, and [`HostedAuthError::Transport`].
#[allow(
    clippy::future_not_send,
    reason = "Send-ness follows the host transport; WASM transports are !Send by design"
)]
pub async fn login<T: HttpTransport>(
    transport: &T,
    endpoint: &ServerEndpoint,
    username: &str,
    password: &SecretString,
    options: AccountLoginOptions,
    now_ms: u64,
) -> Result<AccountCredential, HostedAuthError> {
    if endpoint.databricks_org_id().is_some() {
        return Err(HostedAuthError::UnsupportedAuthentication);
    }
    let info = info_request(endpoint)?;
    let response = transport.send(info).await?;
    let discovery = discovery_from_info_response(endpoint, None, &response)?;
    if discovery.mode != AuthenticationMode::Accounts {
        return Err(HostedAuthError::UnsupportedAuthentication);
    }
    let request = login_request(endpoint, username, password, options)?;
    let response = transport.send(request).await?;
    check_json_response(&response, false)?;
    credential_from_login(&response.body, now_ms)
}

/// `POST /auth/login` with the JSON credentials.
/// # Errors
/// See [`ServerEndpoint::request_with`].
pub fn login_request(
    endpoint: &ServerEndpoint,
    username: &str,
    password: &SecretString,
    options: AccountLoginOptions,
) -> Result<HttpRequest, HostedAuthError> {
    let mut request =
        endpoint.request_with("POST", "/auth/login", &[], "application/json", None)?;
    request
        .headers
        .push(HttpHeader::new("Content-Type", "application/json"));
    let mut body = json!({"username": username, "password": password.expose()});
    if options.issue_refresh
        && let Some(object) = body.as_object_mut()
    {
        object.insert("issue_refresh".into(), Value::Bool(true));
    }
    request.body = Some(body.to_string().into_bytes());
    Ok(request)
}

/// Decodes the login (or ticket poll) body into a credential.
/// # Errors
/// [`HostedAuthError::MalformedResponse`] for a missing field, a blank user id or a non-positive expiry; [`HostedAuthError::Unauthorized`] for a token that is not a valid bearer.
pub fn credential_from_login(
    body: &[u8],
    now_ms: u64,
) -> Result<AccountCredential, HostedAuthError> {
    let value: Value = serde_json::from_slice(body).map_err(|error| malformed(&error))?;
    let token = value
        .get("token")
        .and_then(Value::as_str)
        .ok_or_else(|| malformed(&"login response has no token"))?;
    validate_bearer(token)?;
    let user_id = value
        .get("user")
        .and_then(|user| user.get("id"))
        .or_else(|| value.get("user_id"))
        .and_then(Value::as_str)
        .filter(|id| !id.trim().is_empty())
        .ok_or_else(|| malformed(&"login response has no user id"))?;
    let expires_at_ms = expiry_ms(value.get("expires_in"), now_ms)
        .ok_or_else(|| malformed(&"login response has no positive expires_in"))?;
    let refresh_token = value
        .get("refresh_token")
        .and_then(Value::as_str)
        .filter(|token| !token.is_empty())
        .map(SecretString::new);
    Ok(AccountCredential {
        token: SecretString::new(token),
        user_id: user_id.to_owned(),
        expires_at_ms,
        refresh_token,
    })
}

pub(crate) fn expiry_ms(value: Option<&Value>, now_ms: u64) -> Option<u64> {
    let seconds = value?.as_f64().filter(|s| s.is_finite() && *s > 0.0)?;
    Some(now_ms.saturating_add(seconds_to_ms(seconds)))
}

#[allow(
    clippy::as_conversions,
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss,
    reason = "float-to-int `as` saturates, which is the wanted behaviour for huge lifetimes"
)]
pub(crate) fn seconds_to_ms(seconds: f64) -> u64 {
    (seconds * 1000.0).floor() as u64
}

fn malformed(detail: &impl ToString) -> HostedAuthError {
    HostedAuthError::MalformedResponse {
        detail: detail.to_string(),
    }
}

/// Current version of the saved credential record.
pub const ACCOUNT_RECORD_VERSION: u64 = 1;

/// The secure-store key for `scope`.
#[must_use]
pub fn store_key(scope: &ServerIdentityScope) -> SecureStoreKey {
    SecureStoreKey::new(SecureStoreKey::ACCOUNTS_NAMESPACE, scope.account_id())
}

impl AccountCredential {
    /// The versioned record bytes: `{"version":1,"token","userID","expiresAtMs","refreshToken"?}`.
    #[must_use]
    pub fn to_record(&self) -> Vec<u8> {
        let mut record = Map::new();
        record.insert("version".into(), json!(ACCOUNT_RECORD_VERSION));
        record.insert("token".into(), json!(self.token.expose()));
        record.insert("userID".into(), json!(self.user_id));
        record.insert("expiresAtMs".into(), json!(self.expires_at_ms));
        if let Some(refresh) = &self.refresh_token {
            record.insert("refreshToken".into(), json!(refresh.expose()));
        }
        Value::Object(record).to_string().into_bytes()
    }

    /// Decodes [`AccountCredential::to_record`] output.
    /// # Errors
    /// [`HostedAuthError::InvalidCredentialRecord`] for anything else, including another version or an invalid token.
    pub fn from_record(bytes: &[u8]) -> Result<Self, HostedAuthError> {
        let invalid = || HostedAuthError::InvalidCredentialRecord;
        let value: Value = serde_json::from_slice(bytes).map_err(|_| invalid())?;
        if value.get("version").and_then(Value::as_u64) != Some(ACCOUNT_RECORD_VERSION) {
            return Err(invalid());
        }
        let token = value
            .get("token")
            .and_then(Value::as_str)
            .ok_or_else(invalid)?;
        validate_bearer(token).map_err(|_| invalid())?;
        let user_id = value
            .get("userID")
            .and_then(Value::as_str)
            .filter(|id| !id.trim().is_empty())
            .ok_or_else(invalid)?;
        let expires_at_ms = value
            .get("expiresAtMs")
            .and_then(Value::as_u64)
            .ok_or_else(invalid)?;
        let refresh_token = match value.get("refreshToken") {
            None | Some(Value::Null) => None,
            Some(Value::String(token)) if !token.is_empty() => {
                Some(SecretString::new(token.clone()))
            }
            Some(_) => return Err(invalid()),
        };
        Ok(Self {
            token: SecretString::new(token),
            user_id: user_id.to_owned(),
            expires_at_ms,
            refresh_token,
        })
    }
}

/// Saves `credential` for its account on `endpoint`, after checking it belongs there.
/// # Errors
/// [`HostedAuthError::InvalidCredentialRecord`] for a blank user id or an already-expired credential; [`HostedAuthError::Unauthorized`] for an invalid token (nothing is written); [`HostedAuthError::Store`] when the host store fails.
#[allow(
    clippy::future_not_send,
    reason = "Send-ness follows the host store; WASM stores are !Send by design"
)]
pub async fn save_credential<S: SecureStore>(
    store: &S,
    endpoint: &ServerEndpoint,
    credential: &AccountCredential,
    now_ms: u64,
) -> Result<ServerIdentityScope, HostedAuthError> {
    if credential.user_id.trim().is_empty() || credential.expires_at_ms <= now_ms {
        return Err(HostedAuthError::InvalidCredentialRecord);
    }
    validate_bearer(credential.token.expose())?;
    let scope = endpoint.identity_scope(&credential.user_id);
    store.set(store_key(&scope), credential.to_record()).await?;
    Ok(scope)
}

/// Loads the credential saved for `scope`; `Ok(None)` when none is saved.
/// # Errors
/// [`HostedAuthError::Store`], [`HostedAuthError::InvalidCredentialRecord`] for an unreadable record or one saved for another account, and [`HostedAuthError::CredentialExpired`] once it is past its expiry.
#[allow(
    clippy::future_not_send,
    reason = "Send-ness follows the host store; WASM stores are !Send by design"
)]
pub async fn load_credential<S: SecureStore>(
    store: &S,
    scope: &ServerIdentityScope,
    now_ms: u64,
) -> Result<Option<AccountCredential>, HostedAuthError> {
    let Some(bytes) = store.get(store_key(scope)).await? else {
        return Ok(None);
    };
    let credential = AccountCredential::from_record(&bytes)?;
    if credential.user_id != scope.user_id {
        return Err(HostedAuthError::InvalidCredentialRecord);
    }
    if credential.expires_at_ms <= now_ms {
        return Err(HostedAuthError::CredentialExpired);
    }
    Ok(Some(credential))
}

/// Deletes the credential saved for `scope` (absent is fine).
/// # Errors
/// [`HostedAuthError::Store`].
#[allow(
    clippy::future_not_send,
    reason = "Send-ness follows the host store; WASM stores are !Send by design"
)]
pub async fn remove_credential<S: SecureStore>(
    store: &S,
    scope: &ServerIdentityScope,
) -> Result<(), HostedAuthError> {
    store.delete(store_key(scope)).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use futures::executor::block_on;

    use super::*;
    use crate::auth::testing::{MemoryStore, ScriptedTransport};

    const NOW: u64 = 1_700_000_000_000;

    fn cred(token: &str, user: &str, expires_at_ms: u64) -> AccountCredential {
        AccountCredential {
            token: SecretString::new(token),
            user_id: user.into(),
            expires_at_ms,
            refresh_token: None,
        }
    }

    #[test]
    #[allow(clippy::too_many_lines, reason = "consolidated test cases")]
    fn login_records_and_keychain_isolation() {
        use HostedAuthError as E;

        let ep = ServerEndpoint::new("https://127.0.0.1:8443/api").unwrap();
        let t = ScriptedTransport::new();
        t.json(200, r#"{"single_user":false,"accounts_enabled":true}"#)
            .json(
                200,
                r#"{"token":"tok","expires_in":3600,"user":{"id":"alice"},"refresh_token":"r1"}"#,
            )
            .json(200, r#"{"single_user":false,"accounts_enabled":true}"#)
            .json(401, r#"{"error":"bad pw"}"#);
        let got = block_on(login(
            &t,
            &ep,
            "alice",
            &SecretString::new("pw"),
            AccountLoginOptions {
                issue_refresh: true,
            },
            NOW,
        ))
        .unwrap();
        assert_eq!(
            (
                got.user_id.as_str(),
                got.expires_at_ms,
                format!("{got:?}").as_str()
            ),
            ("alice", NOW + 3_600_000, "AccountCredential(redacted)")
        );
        assert_eq!(
            block_on(login(
                &t,
                &ep,
                "alice",
                &SecretString::new("x"),
                AccountLoginOptions::default(),
                NOW
            )),
            Err(E::Unauthorized {
                reason: Some("bad pw".into())
            })
        );
        assert_eq!(
            credential_from_login(br#"{"token":"a b","expires_in":1,"user":{"id":"a"}}"#, NOW),
            Err(E::Unauthorized { reason: None })
        );

        let store = MemoryStore::default();
        let ma = ServerEndpoint::new("https://omni.example/api/a").unwrap();
        let mb = ServerEndpoint::new("https://omni.example/api/b").unwrap();
        assert!(block_on(save_credential(&store, &ma, &cred("t", "alice", NOW), NOW)).is_err());
        let aa = block_on(save_credential(
            &store,
            &ma,
            &cred("t1", "alice", NOW + 60_000),
            NOW,
        ))
        .unwrap();
        let ab = block_on(save_credential(
            &store,
            &mb,
            &cred("t2", "alice", u64::MAX),
            NOW,
        ))
        .unwrap();
        assert_eq!(
            block_on(load_credential(&store, &aa, NOW))
                .unwrap()
                .unwrap()
                .token
                .expose(),
            "t1"
        );
        assert_eq!(
            block_on(load_credential(&store, &aa, NOW + 60_001)),
            Err(E::CredentialExpired)
        );
        block_on(remove_credential(&store, &aa)).unwrap();
        assert_eq!(
            block_on(load_credential(&store, &ab, NOW))
                .unwrap()
                .unwrap()
                .token
                .expose(),
            "t2"
        );
        assert_eq!(
            AccountCredential::from_record(
                br#"{"version":2,"token":"t","userID":"a","expiresAtMs":1}"#
            ),
            Err(E::InvalidCredentialRecord)
        );
    }
}
