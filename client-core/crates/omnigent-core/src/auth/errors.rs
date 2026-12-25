//! Auth error taxonomy.

use std::fmt;

use super::{EntropyError, SecureStoreError};
use crate::http::TransportError;
use crate::macros::pub_enums;

pub_enums! {
    /// What a UI needs to know about an auth failure.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum AuthFailure {
        Expired => "The credential or grant outlived its lifetime; signing in again fixes it.",
        EndedByServer => "The server revoked or rejected the session or grant.",
        SignInRequired => "There is no usable credential; the user must sign in.",
        Refused { reason: Option<String> => "The server's reason, verbatim, when it gave one." } => "The server or identity provider declined the sign-in.",
        Transport => "The server could not be reached or answered unexpectedly; credentials are kept.",
        Failed => "Anything else (invalid input, malformed response, storage failure).",
    }
}

fn login_rejected_display(reason: Option<&str>) -> String {
    match reason {
        Some(r) if !r.is_empty() => format!("Browser login failed: {r}"),
        _ => "Browser login failed. Start a new sign-in.".to_owned(),
    }
}

fn non_empty_or<'a>(value: Option<&'a str>, fallback: &'a str) -> &'a str {
    value.filter(|s| !s.is_empty()).unwrap_or(fallback)
}

pub_enums! {
    /// Endpoint, discovery, accounts, ticket and identity failures.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum HostedAuthError {
        #[error("Use an HTTPS API URL including its mount path, or an HTTP loopback root for local mode. Databricks workspace hosts allow one numeric ?o=workspace-id selector. Omit credentials, fragments, and other query parameters.")] InvalidBaseUrl => "The API root is not an https URL (or literal loopback http root) the client accepts.",
        #[error("Connect to the server before loading sessions.")] NotConnected => "A request was attempted before `connect` succeeded, or after the connection ended.",
        #[error("This authentication method is unavailable for this deployment. Use hosted bearer authentication or explicit local single-user mode.")] UnsupportedAuthentication => "The server's auth mode does not support this sign-in method.",
        #[error("The server did not confirm an authenticated identity.")] IdentityUnavailable => "`/v1/me` did not confirm a non-empty identity.",
        #[error("The authenticated account differs from the saved account. Sign out and reconnect.")] IdentityMismatch => "`/v1/me` confirmed a different account than the saved or pinned one.",
        #[error("Browser login expired. Start a new sign-in.")] BrowserLoginExpired { reason: Option<String> => "The server's `error` text, when present." } => "The browser ticket expired, was denied, or is unknown (`410`).",
        #[error("{}", login_rejected_display(reason.as_deref()))] BrowserLoginRejected {
            status: u16 => "HTTP status.",
            reason: Option<String> => "The server's `error` text, when present.",
        } => "The ticket poll's PKCE proof was rejected (`400` missing/invalid, `403` mismatch).",
        #[error("{}", non_empty_or(message.as_deref(), "This server needs a newer sign-in method. Update the app."))] LoginUpgradeRequired { message: Option<String> => "The server's instruction text." } => "`POST /auth/cli-login` answered the legacy `upgrade-required` sentinel.",
        #[error("The server returned data this app could not read. Check the server version.")] MalformedResponse { detail: String => "What was wrong, for logs." } => "The response body is not what the contract promises.",
        #[error("The server redirected this request. Use the direct API address.")] RedirectNotAllowed => "A 3xx, or a login URL pointing somewhere the client must not go.",
        #[error("Sign in again or provide a valid bearer token for this server.")] Unauthorized { reason: Option<String> => "The server's `error` text, when present." } => "`401`: the credential is missing, invalid or ended.",
        #[error("The server denied access to this resource.")] Forbidden => "`403`.",
        #[error("The server did not create the account.")] AccountRefused {
            status: u16 => "HTTP status.",
            reason: Option<String> => "The server's `error` text, when present.",
        } => "Creating an account was refused (`400` or `409`).",
        #[error("The server returned HTTP {status}. Check that it is running and try again.")] HttpStatus { status: u16 => "HTTP status." } => "Any other non-success status.",
        #[error("Could not reach the server ({0}). Check the address and network connection.")] Transport(#[from] TransportError) => "The host transport failed.",
        #[error("Your saved sign-in has expired. Sign in again to reconnect.")] CredentialExpired => "The saved credential is past its expiry.",
        #[error("The saved sign-in could not be read. Sign in again.")] InvalidCredentialRecord => "A saved credential record could not be decoded.",
        #[error("The sign-in could not be saved in Keychain. Unlock this device and try again.")] Store(#[from] SecureStoreError) => "The secure store failed.",
        #[error("Could not start a secure sign-in. Try again.")] Entropy(#[from] EntropyError) => "The host could not supply randomness.",
    }
}

impl HostedAuthError {
    /// The UI-level classification.
    #[must_use]
    pub fn failure(&self) -> AuthFailure {
        match self {
            Self::CredentialExpired | Self::BrowserLoginExpired { .. } => AuthFailure::Expired,
            Self::Unauthorized { .. } | Self::NotConnected => AuthFailure::SignInRequired,
            Self::IdentityMismatch => AuthFailure::EndedByServer,
            Self::BrowserLoginRejected { reason, .. } | Self::AccountRefused { reason, .. } => {
                AuthFailure::Refused {
                    reason: reason.clone(),
                }
            }
            Self::Transport(_) | Self::HttpStatus { .. } => AuthFailure::Transport,
            Self::InvalidBaseUrl
            | Self::UnsupportedAuthentication
            | Self::IdentityUnavailable
            | Self::LoginUpgradeRequired { .. }
            | Self::MalformedResponse { .. }
            | Self::RedirectNotAllowed
            | Self::Forbidden
            | Self::InvalidCredentialRecord
            | Self::Store(_)
            | Self::Entropy(_) => AuthFailure::Failed,
        }
    }
}

pub_enums! {
    /// Why an OIDC request counted as a network failure.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum NetworkCause {
        Transport(TransportError) => "The host transport failed.",
        Status(u16) => "An unexpected status (including a 3xx, which is never followed).",
        InvalidToken => "A 200 whose token is missing or unsafe for a header.",
    }
    /// Why the native-token exchange failed.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum ExchangeFailure {
        Status {
            status: u16 => "HTTP status.",
            error: Option<String> => "RFC 6749 `error`.",
        } => "A non-200 answer, with the OAuth `error` code when the body had one.",
        InvalidToken => "A 200 whose token is missing or unsafe for a header.",
    }
    /// How a best-effort `POST /oauth/revoke` went.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum RevokeOutcome {
        Revoked => "The server answered 200; the grant is dead (or was already).",
        Failed(NetworkCause) => "The revoke did not go through; the grant may stay live until it expires.",
    }
    /// Why an OIDC sign-in, renewal or session check failed.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum OidcError {
        InvalidServerUrl => "The server URL has no http(s) origin to sign in to.",
        RedirectNotAccepted { host: String => "The server's host label." } => "The redirect URI is not one this server accepts for native sign-in.",
        BrowserUnavailable { host: String => "The server's host label." } => "The system sign-in sheet (or the RNG behind it) could not start.",
        InvalidCallback { host: String => "The server's host label." } => "The callback is not this sign-in's (wrong URI or state, no code).",
        SignInRefused {
            host: String => "The server's host label.",
            description: Option<String> => "The callback's `error_description`.",
        } => "The server or `IdP` declined the sign-in on the callback.",
        ExchangeFailed {
            host: String => "The server's host label.",
            cause: ExchangeFailure => "What failed.",
        } => "The code exchange failed; retrying may work.",
        GrantExpired { host: String => "The server's host label." } => "The stored grant is past its lifetime (`expired_token`); it has been forgotten.",
        GrantRejected { host: String => "The server's host label." } => "The server revoked or rejected the stored grant (`invalid_grant`); it has been forgotten.",
        NoStoredGrant { host: String => "The server's host label." } => "No usable grant is stored, or the server cannot refresh one (404).",
        Network {
            host: String => "The server's host label.",
            cause: NetworkCause => "What failed.",
        } => "The server could not be reached or answered unexpectedly; any stored grant is kept.",
        SessionRejected { host: String => "The server's host label." } => "The server refused a freshly minted session.",
        Store {
            host: String => "The server's host label.",
            error: SecureStoreError => "The host's error.",
        } => "The secure store failed.",
        GrantNotSaved {
            host: String => "The server's host label.",
            error: SecureStoreError => "The host store's error.",
            revocation: RevokeOutcome => "How the compensating revoke went.",
        } => "The server issued a refresh grant that could not be saved; it was revoked so it does not stay live on the server.",
        InvalidGrantRecord { host: String => "The server's host label." } => "The saved grant record could not be decoded.",
        Cancelled => "The work was superseded by a sign-out for the same origin.",
    }
}

impl OidcError {
    /// The UI-level classification.
    #[must_use]
    pub fn failure(&self) -> AuthFailure {
        match self {
            Self::GrantExpired { .. } => AuthFailure::Expired,
            Self::GrantRejected { .. } | Self::SessionRejected { .. } => AuthFailure::EndedByServer,
            Self::NoStoredGrant { .. } => AuthFailure::SignInRequired,
            Self::SignInRefused { description, .. } => AuthFailure::Refused {
                reason: description.clone().filter(|text| !text.is_empty()),
            },
            Self::Network { .. } => AuthFailure::Transport,
            Self::InvalidServerUrl
            | Self::RedirectNotAccepted { .. }
            | Self::BrowserUnavailable { .. }
            | Self::InvalidCallback { .. }
            | Self::ExchangeFailed { .. }
            | Self::Store { .. }
            | Self::GrantNotSaved { .. }
            | Self::InvalidGrantRecord { .. }
            | Self::Cancelled => AuthFailure::Failed,
        }
    }

    /// Whether this is a connection error, never a reason to sign in again.
    #[must_use]
    pub const fn is_network_failure(&self) -> bool {
        matches!(self, Self::Network { .. })
    }
}

impl fmt::Display for OidcError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidServerUrl => f.write_str("Enter a valid server URL."),
            Self::RedirectNotAccepted { host } => write!(
                f,
                "{host} doesn't support signing in from this app. Update the server and try again."
            ),
            Self::BrowserUnavailable { host } => {
                write!(f, "Couldn't open the sign-in page for {host}. Try again.")
            }
            Self::InvalidCallback { host } => {
                write!(f, "Sign-in to {host} didn't complete. Try again.")
            }
            Self::SignInRefused { host, description } => match description {
                Some(description) if !description.is_empty() => f.write_str(description),
                _ => write!(f, "{host} didn't accept the sign-in. Try again."),
            },
            Self::ExchangeFailed { host, .. } => {
                write!(f, "Couldn't finish signing in to {host}. Try again.")
            }
            Self::GrantExpired { host } => write!(
                f,
                "Your sign-in to {host} has expired. Sign in again to continue."
            ),
            Self::GrantRejected { host } => {
                write!(f, "{host} ended your session. Sign in again to continue.")
            }
            Self::NoStoredGrant { host } => write!(f, "Sign in to {host} to continue."),
            Self::Network { host, .. } => write!(
                f,
                "Couldn't reach {host}. Check your connection and try again."
            ),
            Self::SessionRejected { host } => write!(
                f,
                "{host} didn't accept the session. Sign in again to continue."
            ),
            Self::Store { .. } | Self::GrantNotSaved { .. } => {
                f.write_str("Could not access the saved sign-in. Unlock the device and try again.")
            }
            Self::InvalidGrantRecord { .. } => {
                f.write_str("The saved sign-in is invalid. Sign in again.")
            }
            Self::Cancelled => f.write_str("Sign-in was cancelled."),
        }
    }
}

impl std::error::Error for OidcError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Network {
                cause: NetworkCause::Transport(error),
                ..
            } => Some(error),
            Self::Store { error, .. } | Self::GrantNotSaved { error, .. } => Some(error),
            _ => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use std::error::Error as _;

    use super::*;
    use crate::http::TransportError;

    #[test]
    fn errors_keep_sources_hide_detail_and_map_taxonomy() {
        use AuthFailure as F;
        let tr = TransportError::Cancelled;
        assert!(
            !HostedAuthError::MalformedResponse {
                detail: "hidden".into()
            }
            .to_string()
            .contains("hidden")
        );
        assert_eq!(
            HostedAuthError::from(tr.clone())
                .source()
                .map(ToString::to_string),
            Some(tr.to_string())
        );
        let net = OidcError::Network {
            host: "h".into(),
            cause: NetworkCause::Transport(tr.clone()),
        };
        assert_eq!(net.source().map(ToString::to_string), Some(tr.to_string()));
        assert_eq!(
            OidcError::SignInRefused {
                host: "h".into(),
                description: Some("d".into())
            }
            .failure(),
            F::Refused {
                reason: Some("d".into())
            }
        );
        assert_eq!(
            HostedAuthError::IdentityMismatch.failure(),
            F::EndedByServer
        );
    }
}
