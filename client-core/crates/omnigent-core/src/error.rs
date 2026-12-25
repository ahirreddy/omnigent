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
    #[derive(Debug, Clone, PartialEq, Eq, Error)] pub enum CoreError {
        #[error("{message}")] InvalidUrl { message: String },
        #[error("{0}")] Transport(#[from] TransportError),
        #[error("server answered HTTP {status}")] HttpStatus { status: u16, body: String },
        #[error("could not decode server response: {message}")] Decode { message: String },
        #[error("{0}")] Auth(#[from] HostedAuthError),
        #[error("{0}")] Oidc(#[from] OidcError),
        #[error("{0}")] Link(#[from] LinkError),
        #[error("{0}")] Watch(#[from] WatchError),
        #[error("{0}")] Sync(#[from] SyncError),
        #[error("{0}")] ConfigurationRead(#[from] ConfigurationReadError),
        #[error("{0}")] RowOps(#[from] RowOpError),
        #[error("{0}")] Settings(#[from] SettingsError),
        #[error("{0}")] ManagedConfig(#[from] ManagedConfigError),
        #[error("{0}")] DeepLink(#[from] DeepLinkError),
        #[error("{0}")] Notification(#[from] NotificationError),
    }
}
