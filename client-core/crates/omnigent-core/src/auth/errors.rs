//! Auth error taxonomy.

use std::fmt;

use super::{EntropyError, SecureStoreError};
use crate::http::TransportError;
use crate::macros::pub_enums;

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AuthFailure { Expired, EndedByServer, SignInRequired, Refused { reason: Option<String> }, Transport, Failed }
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
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum HostedAuthError {
        #[error("Use an HTTPS API URL including its mount path, or an HTTP loopback root for local mode. Databricks workspace hosts allow one numeric ?o=workspace-id selector. Omit credentials, fragments, and other query parameters.")] InvalidBaseUrl,
        #[error("Connect to the server before loading sessions.")] NotConnected,
        #[error("This authentication method is unavailable for this deployment. Use hosted bearer authentication or explicit local single-user mode.")] UnsupportedAuthentication,
        #[error("The server did not confirm an authenticated identity.")] IdentityUnavailable,
        #[error("The authenticated account differs from the saved account. Sign out and reconnect.")] IdentityMismatch,
        #[error("Browser login expired. Start a new sign-in.")] BrowserLoginExpired { reason: Option<String> },
        #[error("{}", login_rejected_display(reason.as_deref()))] BrowserLoginRejected { status: u16, reason: Option<String> },
        #[error("{}", non_empty_or(message.as_deref(), "This server needs a newer sign-in method. Update the app."))] LoginUpgradeRequired { message: Option<String> },
        #[error("The server returned data this app could not read. Check the server version.")] MalformedResponse { detail: String },
        #[error("The server redirected this request. Use the direct API address.")] RedirectNotAllowed,
        #[error("Sign in again or provide a valid bearer token for this server.")] Unauthorized { reason: Option<String> },
        #[error("The server denied access to this resource.")] Forbidden,
        #[error("The server did not create the account.")] AccountRefused { status: u16, reason: Option<String> },
        #[error("The server returned HTTP {status}. Check that it is running and try again.")] HttpStatus { status: u16 },
        #[error("Could not reach the server ({0}). Check the address and network connection.")] Transport(#[from] TransportError),
        #[error("Your saved sign-in has expired. Sign in again to reconnect.")] CredentialExpired,
        #[error("The saved sign-in could not be read. Sign in again.")] InvalidCredentialRecord,
        #[error("The sign-in could not be saved in Keychain. Unlock this device and try again.")] Store(#[from] SecureStoreError),
        #[error("Could not start a secure sign-in. Try again.")] Entropy(#[from] EntropyError),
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
            _ => AuthFailure::Failed,
        }
    }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum NetworkCause { Transport(TransportError), Status(u16), InvalidToken }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum ExchangeFailure { Status { status: u16, error: Option<String> }, InvalidToken }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum RevokeOutcome { Revoked, Failed(NetworkCause) }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum OidcError {
        InvalidServerUrl, RedirectNotAccepted { host: String }, BrowserUnavailable { host: String },
        InvalidCallback { host: String }, SignInRefused { host: String, description: Option<String> },
        ExchangeFailed { host: String, cause: ExchangeFailure }, GrantExpired { host: String },
        GrantRejected { host: String }, NoStoredGrant { host: String },
        Network { host: String, cause: NetworkCause }, SessionRejected { host: String },
        Store { host: String, error: SecureStoreError },
        GrantNotSaved { host: String, error: SecureStoreError, revocation: RevokeOutcome },
        InvalidGrantRecord { host: String }, Cancelled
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
                reason: description.clone().filter(|t| !t.is_empty()),
            },
            Self::Network { .. } => AuthFailure::Transport,
            _ => AuthFailure::Failed,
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
        let (pre, host, post) = match self {
            Self::InvalidServerUrl => ("Enter a valid server URL.", "", ""),
            Self::RedirectNotAccepted { host } => (
                "",
                host.as_str(),
                " doesn't support signing in from this app. Update the server and try again.",
            ),
            Self::BrowserUnavailable { host } => (
                "Couldn't open the sign-in page for ",
                host.as_str(),
                ". Try again.",
            ),
            Self::InvalidCallback { host } => {
                ("Sign-in to ", host.as_str(), " didn't complete. Try again.")
            }
            Self::SignInRefused {
                description: Some(d),
                ..
            } if !d.is_empty() => (d.as_str(), "", ""),
            Self::SignInRefused { host, .. } => {
                ("", host.as_str(), " didn't accept the sign-in. Try again.")
            }
            Self::ExchangeFailed { host, .. } => (
                "Couldn't finish signing in to ",
                host.as_str(),
                ". Try again.",
            ),
            Self::GrantExpired { host } => (
                "Your sign-in to ",
                host.as_str(),
                " has expired. Sign in again to continue.",
            ),
            Self::GrantRejected { host } => (
                "",
                host.as_str(),
                " ended your session. Sign in again to continue.",
            ),
            Self::NoStoredGrant { host } => ("Sign in to ", host.as_str(), " to continue."),
            Self::Network { host, .. } => (
                "Couldn't reach ",
                host.as_str(),
                ". Check your connection and try again.",
            ),
            Self::SessionRejected { host } => (
                "",
                host.as_str(),
                " didn't accept the session. Sign in again to continue.",
            ),
            Self::Store { .. } | Self::GrantNotSaved { .. } => (
                "Could not access the saved sign-in. Unlock the device and try again.",
                "",
                "",
            ),
            Self::InvalidGrantRecord { .. } => {
                ("The saved sign-in is invalid. Sign in again.", "", "")
            }
            Self::Cancelled => ("Sign-in was cancelled.", "", ""),
        };
        write!(f, "{pre}{host}{post}")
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
    use super::*;
    use crate::{http::TransportError, testing::eqs};
    use std::error::Error as _;

    #[test]
    fn errors_keep_sources_hide_detail_and_map_taxonomy() {
        let tr = TransportError::Cancelled;
        let net = OidcError::Network {
            host: "h".into(),
            cause: NetworkCause::Transport(tr.clone()),
        };
        assert!(
            !HostedAuthError::MalformedResponse {
                detail: "hidden".into()
            }
            .to_string()
            .contains("hidden")
        );
        eqs! {
            HostedAuthError::from(tr.clone()).source().map(ToString::to_string) => Some(tr.to_string());
            net.source().map(ToString::to_string) => Some(tr.to_string());
            OidcError::SignInRefused { host: "h".into(), description: Some("d".into()) }.failure() => AuthFailure::Refused { reason: Some("d".into()) };
            HostedAuthError::IdentityMismatch.failure() => AuthFailure::EndedByServer;
        }
    }
}
