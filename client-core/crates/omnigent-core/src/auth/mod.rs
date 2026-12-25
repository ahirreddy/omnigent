//! Hosted authentication: mode resolution, accounts, OIDC, PKCE, token refresh.

use crate::macros::{pub_enums, pub_structs};
use std::fmt;
use std::future::Future;

pub mod account_creation;
pub mod accounts;
pub mod databricks;
pub mod endpoint;
pub mod error_text;
pub mod errors;
pub mod hosted;
pub mod mode;
pub mod oidc;
pub mod oidc_session;
pub mod pkce;
pub mod ticket;
pub mod workspace;

#[cfg(test)]
mod loopback_tests;
#[cfg(test)]
pub(crate) mod testing;

/// A credential (token, password, verifier).
#[derive(Clone, PartialEq, Eq, Hash, Default)]
pub struct SecretString(String);

impl SecretString {
    /// Wraps `value`.
    pub fn new(value: impl Into<String>) -> Self {
        Self(value.into())
    }

    /// The secret value.
    #[must_use]
    pub fn expose(&self) -> &str {
        &self.0
    }

    /// Whether the secret is the empty string.
    #[must_use]
    pub const fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    /// The secret value, consuming the wrapper.
    #[must_use]
    pub fn into_inner(self) -> String {
        self.0
    }
}

impl fmt::Debug for SecretString {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("SecretString(<redacted>)")
    }
}

impl From<String> for SecretString {
    fn from(value: String) -> Self {
        Self(value)
    }
}

impl From<&str> for SecretString {
    fn from(value: &str) -> Self {
        Self(value.to_owned())
    }
}

pub_structs! {
    /// Tokens a sign-in or refresh produced.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct TokenSet {
        pub access_token: SecretString => "The bearer (or session-cookie) value for API requests.",
        pub refresh_token: Option<SecretString> => "The grant to mint the next access token, when the server issued one.",
        pub expires_at_ms: Option<u64> => "When `access_token` stops working, in ms since the Unix epoch; `None` when unknown.",
        pub user_id: Option<String> => "The server's user id for the signed-in account, when it said.",
    }
}

impl TokenSet {
    /// Whether `access_token` is past its expiry at `now_ms`. Unknown expiry is never expired.
    #[must_use]
    pub fn is_expired(&self, now_ms: u64) -> bool {
        self.expires_at_ms.is_some_and(|expiry| expiry <= now_ms)
    }
}

/// Where a secret lives in the host's secure store.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct SecureStoreKey {
    /// Which flow owns the item, e.g. [`SecureStoreKey::OIDC_NAMESPACE`].
    pub namespace: String,
    /// The item within the namespace, usually a normalized server origin or a scope string.
    pub account: String,
}

impl SecureStoreKey {
    /// OIDC refresh grants, keyed by normalized server origin.
    pub const OIDC_NAMESPACE: &'static str = "oidc";
    /// Accounts-mode bearer credentials, keyed by [`endpoint::ServerIdentityScope::account_id`].
    pub const ACCOUNTS_NAMESPACE: &'static str = "accounts";
    /// Databricks OAuth tokens, keyed by the Databricks credential scope.
    pub const DATABRICKS_NAMESPACE: &'static str = "databricks";

    /// A key from its parts.
    pub fn new(namespace: impl Into<String>, account: impl Into<String>) -> Self {
        Self {
            namespace: namespace.into(),
            account: account.into(),
        }
    }
}

/// Why the host's secure store failed.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Error))]
pub enum SecureStoreError {
    /// The store cannot be read right now, typically because the device is locked.
    Unavailable {
        /// Host-provided detail (e.g. the `OSStatus`).
        message: String,
    },
    /// Any other storage failure.
    Other {
        /// Host-provided detail.
        message: String,
    },
}

impl fmt::Display for SecureStoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Unavailable { message } => write!(f, "secure storage unavailable: {message}"),
            Self::Other { message } => write!(f, "secure storage failed: {message}"),
        }
    }
}

impl std::error::Error for SecureStoreError {}

#[cfg(feature = "uniffi")]
impl From<uniffi::UnexpectedUniFFICallbackError> for SecureStoreError {
    fn from(error: uniffi::UnexpectedUniFFICallbackError) -> Self {
        Self::Other {
            message: format!("unexpected secure store error: {}", error.reason),
        }
    }
}

/// Host secure storage of byte values.
pub trait SecureStore {
    /// The bytes stored under `key`.
    fn get(
        &self,
        key: SecureStoreKey,
    ) -> impl Future<Output = Result<Option<Vec<u8>>, SecureStoreError>>;

    /// Stores `value` under `key`, replacing any previous value.
    fn set(
        &self,
        key: SecureStoreKey,
        value: Vec<u8>,
    ) -> impl Future<Output = Result<(), SecureStoreError>>;

    /// Removes `key`.
    fn delete(&self, key: SecureStoreKey) -> impl Future<Output = Result<(), SecureStoreError>>;
}

pub_enums! {
    /// Why the host could not supply random bytes.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum EntropyError {
        #[error("random bytes unavailable: {message}")] Unavailable { message: String => "Host-provided detail." } => "The platform RNG failed.",
        #[error("asked for {requested} random bytes, got {received}")] ShortRead {
            requested: usize => "Bytes asked for.",
            received: usize => "Bytes returned.",
        } => "The host returned fewer bytes than requested.",
    }
}

/// Cryptographically secure random bytes from the host (`SecRandomCopyBytes`, `crypto.getRandomValues`).
pub trait EntropySource {
    /// Exactly `len` random bytes.
    /// # Errors
    /// The platform RNG failed.
    fn random_bytes(&self, len: usize) -> Result<Vec<u8>, EntropyError>;
}

/// The renewal margin cap: refresh at most a minute before expiry.
pub const RENEWAL_MARGIN_MS: u64 = 60_000;
/// Never schedule a renewal further out than a day; the host re-plans on wake anyway.
pub const MAX_RENEWAL_DELAY_MS: u64 = 24 * 3_600_000;

/// How long to wait before renewing a token that expires at `expires_at_ms`.
#[must_use]
pub const fn renewal_delay_ms(expires_at_ms: u64, now_ms: u64) -> u64 {
    let remaining = expires_at_ms.saturating_sub(now_ms);
    let margin = if remaining / 5 < RENEWAL_MARGIN_MS {
        remaining / 5
    } else {
        RENEWAL_MARGIN_MS
    };
    let delay = remaining - margin;
    if delay < MAX_RENEWAL_DELAY_MS {
        delay
    } else {
        MAX_RENEWAL_DELAY_MS
    }
}

/// Whether `token` can go in an `Authorization: Bearer` header or a `Cookie` value unchanged: non-empty, and only RFC 6265 cookie-octets that are also visible ASCII (no space, `"`, `,`, `;`, `\`, or controls).
#[must_use]
pub fn is_header_safe_token(token: &str) -> bool {
    !token.is_empty()
        && token.bytes().all(
            |byte| matches!(byte, 0x21 | 0x23..=0x2B | 0x2D..=0x3A | 0x3C..=0x5B | 0x5D..=0x7E),
        )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn secrets_redact_tokens_expire_and_header_safety_enforced() {
        let secret = SecretString::from("hunter2".to_owned());
        assert!(!secret.is_empty() && SecretString::new("").is_empty());
        assert_eq!(format!("{secret:?}"), "SecretString(<redacted>)");
        let tokens = TokenSet {
            access_token: secret.clone(),
            refresh_token: Some(SecretString::new("refresh-me")),
            expires_at_ms: Some(1_000),
            user_id: Some("u1".into()),
        };
        let debug = format!("{tokens:?}");
        assert!(!debug.contains("hunter2") && !debug.contains("refresh-me"));
        assert!(!tokens.is_expired(999) && tokens.is_expired(1_000));
        assert!(
            !TokenSet {
                expires_at_ms: None,
                ..tokens
            }
            .is_expired(u64::MAX)
        );
        assert_eq!(secret.into_inner(), "hunter2");

        assert!(is_header_safe_token("eyJ.abc-_~+/=.sig"));
        for bad in ["", "a b", "a;b", "a\"b", "a\nb", "é"] {
            assert!(!is_header_safe_token(bad), "{bad:?}");
        }
    }
}
