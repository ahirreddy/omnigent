use thiserror::Error;

use crate::auth::errors::{HostedAuthError, OidcError};
use crate::config::managed::ManagedConfigError;
use crate::config::settings::SettingsError;
use crate::deeplink::DeepLinkError;
use crate::http::TransportError;
use crate::macros::pub_enums;
use crate::notifications::route::NotificationError;
use crate::realtime::{LinkError, WatchError};
use crate::reconcile::{ConfigurationReadError, SyncError};
use crate::reducer::RowOpError;

pub_enums! {
    /// Every failure the core reports to its host.
    #[derive(Debug, Clone, PartialEq, Eq, Error)]
    pub enum CoreError {
        #[error("{message}")] InvalidUrl { message: String => "Why the URL was rejected." } => "The user-entered server URL was rejected before any request.",
        #[error("{0}")] Transport(#[from] TransportError) => "The host transport failed.",
        #[error("server answered HTTP {status}")] HttpStatus {
            status: u16 => "HTTP status code.",
            body: String => "Response body, decoded lossily as UTF-8.",
        } => "The server answered with an unexpected status.",
        #[error("could not decode server response: {message}")] Decode { message: String => "Decoder detail." } => "The response body could not be decoded.",
        #[error("{0}")] Auth(#[from] HostedAuthError) => "Hosted sign-in, identity confirmation or an auth endpoint failed.",
        #[error("{0}")] Oidc(#[from] OidcError) => "Native OIDC sign-in, refresh or sign-out failed.",
        #[error("{0}")] Link(#[from] LinkError) => "A realtime connection failed for good.",
        #[error("{0}")] Watch(#[from] WatchError) => "The session-updates watch set was refused.",
        #[error("{0}")] Sync(#[from] SyncError) => "The conversation sync could not apply an input.",
        #[error("{0}")] ConfigurationRead(#[from] ConfigurationReadError) => "A configuration read was not accepted.",
        #[error("{0}")] RowOps(#[from] RowOpError) => "Row operations did not fit the rows they were applied to.",
        #[error("{0}")] Settings(#[from] SettingsError) => "Saved settings could not be read or written.",
        #[error("{0}")] ManagedConfig(#[from] ManagedConfigError) => "Managed (MDM) preferences are invalid.",
        #[error("{0}")] DeepLink(#[from] DeepLinkError) => "An `omnigent://` link was rejected.",
        #[error("{0}")] Notification(#[from] NotificationError) => "A notification payload or scope was rejected.",
    }
}
