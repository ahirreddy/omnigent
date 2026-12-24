//! The one error type Swift sees; every core error converts into it without losing its kind.

use omnigent_core as core;
use omnigent_core::SessionError;
use omnigent_core::auth::databricks::DatabricksError;
pub use omnigent_core::auth::errors::AuthFailure;
use omnigent_core::auth::errors::{HostedAuthError, OidcError};
use omnigent_core::realtime::{HydrationFailure, LinkError};

const MAX_BODY_CHARS: usize = 1_000;

macro_rules! error_kind_map {
    (
        $(#[$meta:meta])*
        pub enum $Kind:ident => $fn_name:ident(&$Core:path) {
            $( $(#[$vmeta:meta])* $Variant:ident $( ($($t:tt)*) )? $( { $($s:tt)* } )? $( = $extra:tt )?, )*
        }
        $( leading { $( $pre_pat:pat => $PreVar:ident, )* } )?
    ) => {
        $(#[$meta])*
        #[allow(missing_docs, reason = "each variant mirrors the core error variant of the same name")]
        pub enum $Kind { $( $(#[$vmeta])* $Variant, )* }

        const fn $fn_name(error: &$Core) -> $Kind {
            use $Core as Core;
            error_kind_map!(@match error, $Kind,
                [ $( $( $pre_pat => $Kind::$PreVar, )* )? ]
                $( $Variant $( ($($t)*) )? $( { $($s)* } )? $( = $extra )?, )*
            )
        }
    };
    (@match $error:ident, $Kind:ident, [ $($arms:tt)* ]) => { match $error { $($arms)* } };
    (@match $error:ident, $Kind:ident, [ $($arms:tt)* ] $Variant:ident = _, $($rest:tt)*) => {
        error_kind_map!(@match $error, $Kind, [ $($arms)* ] $($rest)*)
    };
    (@match $error:ident, $Kind:ident, [ $($arms:tt)* ] $Variant:ident ( $($t:tt)* ), $($rest:tt)*) => {
        error_kind_map!(@match $error, $Kind, [ $($arms)* Core::$Variant($($t)*) => $Kind::$Variant, ] $($rest)*)
    };
    (@match $error:ident, $Kind:ident, [ $($arms:tt)* ] $Variant:ident { $($s:tt)* }, $($rest:tt)*) => {
        error_kind_map!(@match $error, $Kind, [ $($arms)* Core::$Variant { $($s)* } => $Kind::$Variant, ] $($rest)*)
    };
    (@match $error:ident, $Kind:ident, [ $($arms:tt)* ] $Variant:ident, $($rest:tt)*) => {
        error_kind_map!(@match $error, $Kind, [ $($arms)* Core::$Variant => $Kind::$Variant, ] $($rest)*)
    };
}
pub(crate) use error_kind_map;

error_kind_map! {
    /// The kind of a transport failure.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
    pub enum TransportErrorKind => transport_kind(&core::http::TransportError) {
        Offline { .. }, Timeout { .. }, Cancelled, Tls { .. }, Other { .. },
    }
}

error_kind_map! {
    /// `SessionError` variants.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
    pub enum SessionErrorKind => session_kind(&SessionError) {
        NotConnected, InvalidIdentifier { .. }, InvalidPageLimit { .. }, InvalidPagination,
        MalformedResponse { .. }, RedirectNotAllowed { .. }, Unauthorized { .. }, Forbidden,
        SessionNotFound { .. }, HttpStatus { .. }, Rejected { .. }, Transport(_), Cancelled,
        DeliveryUncertain { .. }, HostOffline { .. }, StreamNotReady, ExecutionUnavailable { .. },
        MessageDenied { .. }, ReadOnly, Offline, EmptyMessage, Busy, Archived, InvalidInput { .. },
        InvalidTitle, Decision(_), Configuration(_), Creation(_), Ledger(_), Draft(_), Upload(_),
        Auth(_), Sync(_), BrowserAction(_), Preview(_),
    }
}

error_kind_map! {
    /// `HostedAuthError` variants.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
    pub enum AuthErrorKind => auth_kind(&HostedAuthError) {
        InvalidBaseUrl, NotConnected, UnsupportedAuthentication, IdentityUnavailable,
        IdentityMismatch, BrowserLoginExpired { .. }, BrowserLoginRejected { .. },
        LoginUpgradeRequired { .. }, MalformedResponse { .. }, RedirectNotAllowed,
        Unauthorized { .. }, Forbidden, AccountRefused { .. }, HttpStatus { .. }, Transport(_),
        CredentialExpired, InvalidCredentialRecord, Store(_), Entropy(_),
    }
}

error_kind_map! {
    /// `OidcError` variants.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
    pub enum OidcErrorKind => oidc_kind(&OidcError) {
        InvalidServerUrl, RedirectNotAccepted { .. }, BrowserUnavailable { .. },
        InvalidCallback { .. }, SignInRefused { .. }, ExchangeFailed { .. }, GrantExpired { .. },
        GrantRejected { .. }, NoStoredGrant { .. }, Network { .. }, SessionRejected { .. },
        Store { .. }, GrantNotSaved { .. }, InvalidGrantRecord { .. }, Cancelled,
    }
}

error_kind_map! {
    /// `LinkError` variants describing why a realtime connection ended.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
    pub enum LinkErrorKind => link_kind(&LinkError) {
        HttpStatus { .. }, UnexpectedContentType { .. }, Connection(_), EndOfStream, Stalled { .. },
        Sse(_), MalformedEvent { .. }, SocketClosed { .. }, MalformedFrame { .. }, SendFailed(_),
        Hydration(_), HostContract { .. }, NotFound = _,
    }
    leading {
        LinkError::HttpStatus { status: 404 }
            | LinkError::Hydration(HydrationFailure::HttpStatus { status: 404 }) => NotFound,
    }
}

error_kind_map! {
    /// `DatabricksError` variants.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
    pub enum DatabricksErrorKind => databricks_kind(&DatabricksError) {
        NotConfigured = _, InvalidClientId, InvalidRedirectUrl, InvalidWorkspace,
        RandomGenerationFailed(_), InvalidCallback, InvalidIssuer, InvalidDiscovery,
        AuthorizationDenied, AuthorizationFailed, LoginInProgress, BrowserUnavailable,
        AuthenticationFailed, NetworkUnavailable(_), TokenExchangeFailed { .. },
        InvalidRefreshGrant, InvalidTokenResponse, Storage(_), InvalidCredentialData,
        CredentialsChanged, InvalidSessionResponse, UnsafeRedirect, WorkspaceChanged,
        UnsafeCookie, MissingCookie, UnexpectedLanding, Rejected { .. }, PresentationUnavailable,
        WorkspaceRequired, ReauthenticationRequired, RecoveryExhausted, SignOutIncomplete { .. },
        Cancelled,
    }
}

/// Every failure the core reports to the host.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
#[allow(
    missing_docs,
    reason = "variants and fields mirror the core error types"
)]
pub enum CoreError {
    #[error("{message}")]
    InvalidUrl { message: String },
    #[error("{message}")]
    Transport {
        kind: TransportErrorKind,
        message: String,
    },
    #[error("server answered HTTP {status}")]
    HttpStatus { status: u16, body: String },
    #[error("{message}")]
    Decode { message: String },
    #[error("{message}")]
    Session {
        kind: SessionErrorKind,
        message: String,
        detail: Option<String>,
        requires_sign_in: bool,
        delivery_uncertain: bool,
    },
    #[error("{message}")]
    Auth {
        kind: AuthErrorKind,
        failure: AuthFailure,
        message: String,
        detail: Option<String>,
    },
    #[error("{message}")]
    Oidc {
        kind: OidcErrorKind,
        failure: AuthFailure,
        message: String,
    },
    #[error("{message}")]
    Link {
        kind: LinkErrorKind,
        message: String,
        requires_sign_in: bool,
    },
    #[error("{message}")]
    Watch { message: String },
    #[error("{message}")]
    Sync { message: String },
    #[error("{message}")]
    ConfigurationRead { message: String },
    #[error("{message}")]
    RowOps { message: String },
    #[error("{message}")]
    Settings { message: String },
    #[error("{message}")]
    ManagedConfig {
        message: String,
        ios_code: u16,
        domain: Option<String>,
    },
    #[error("{message}")]
    DeepLink { message: String },
    #[error("{message}")]
    Notification { message: String },
    #[error("{message}")]
    SecureStore { message: String, unavailable: bool },
    #[error("{message}")]
    Entropy { message: String },
    #[error("{message}")]
    Attachment { message: String },
    #[error("{message}")]
    Workspace {
        kind: crate::workspace::WorkspaceErrorKind,
        message: String,
        requires_sign_in: bool,
    },
    #[error("{message}")]
    Terminal {
        kind: crate::terminal::TerminalErrorKind,
        message: String,
        requires_sign_in: bool,
    },
    #[error("{message}")]
    RemoteBrowser {
        kind: crate::remote_browser::RemoteBrowserErrorKind,
        message: String,
        requires_sign_in: bool,
    },
    #[error("{message}")]
    Databricks {
        kind: DatabricksErrorKind,
        message: String,
        requires_sign_in: bool,
    },
    #[error("{message}")]
    InvalidState { message: String },
    #[error("{message}")]
    MessageCache { message: String },
}

impl CoreError {
    pub(crate) fn invalid_state(message: impl Into<String>) -> Self {
        Self::InvalidState {
            message: message.into(),
        }
    }

    pub(crate) const fn is_unreachable(&self) -> bool {
        match self {
            Self::Transport { kind, .. } => !matches!(kind, TransportErrorKind::Cancelled),
            Self::HttpStatus { status, .. } => matches!(*status, 502..=504),
            Self::Session { kind, .. } => matches!(kind, SessionErrorKind::Transport),
            Self::Auth { failure, .. } | Self::Oidc { failure, .. } => {
                matches!(failure, AuthFailure::Transport)
            }
            _ => false,
        }
    }

    pub(crate) const fn requires_sign_in(&self) -> bool {
        match self {
            Self::Session {
                requires_sign_in, ..
            }
            | Self::Link {
                requires_sign_in, ..
            }
            | Self::Workspace {
                requires_sign_in, ..
            }
            | Self::Terminal {
                requires_sign_in, ..
            }
            | Self::RemoteBrowser {
                requires_sign_in, ..
            }
            | Self::Databricks {
                requires_sign_in, ..
            } => *requires_sign_in,
            Self::Auth { failure, .. } | Self::Oidc { failure, .. } => matches!(
                failure,
                AuthFailure::SignInRequired | AuthFailure::Expired | AuthFailure::EndedByServer
            ),
            _ => false,
        }
    }
}

fn truncated(text: &str) -> String {
    text.chars().take(MAX_BODY_CHARS).collect()
}

impl From<&core::http::TransportError> for TransportErrorKind {
    fn from(error: &core::http::TransportError) -> Self {
        transport_kind(error)
    }
}

impl From<core::http::TransportError> for CoreError {
    fn from(error: core::http::TransportError) -> Self {
        Self::Transport {
            kind: (&error).into(),
            message: error.to_string(),
        }
    }
}

fn auth_detail(error: &HostedAuthError) -> Option<String> {
    match error {
        HostedAuthError::BrowserLoginExpired { reason }
        | HostedAuthError::BrowserLoginRejected { reason, .. }
        | HostedAuthError::AccountRefused { reason, .. }
        | HostedAuthError::Unauthorized { reason } => reason.clone(),
        HostedAuthError::MalformedResponse { detail } => Some(detail.clone()),
        HostedAuthError::Transport(error) => Some(error.to_string()),
        HostedAuthError::Store(error) => Some(error.to_string()),
        HostedAuthError::Entropy(error) => Some(error.to_string()),
        HostedAuthError::HttpStatus { status } => Some(format!("HTTP {status}")),
        _ => None,
    }
}

impl From<HostedAuthError> for CoreError {
    fn from(error: HostedAuthError) -> Self {
        Self::Auth {
            kind: auth_kind(&error),
            failure: error.failure(),
            message: error.to_string(),
            detail: auth_detail(&error),
        }
    }
}

impl From<OidcError> for CoreError {
    fn from(error: OidcError) -> Self {
        Self::Oidc {
            kind: oidc_kind(&error),
            failure: error.failure(),
            message: error.to_string(),
        }
    }
}

impl From<LinkError> for CoreError {
    fn from(error: LinkError) -> Self {
        Self::Link {
            kind: link_kind(&error),
            requires_sign_in: error.requires_sign_in(),
            message: error.to_string(),
        }
    }
}

fn session_detail(error: &SessionError) -> Option<String> {
    match error {
        SessionError::InvalidIdentifier { value } => Some(format!("identifier {value:?}")),
        SessionError::InvalidPageLimit { limit } => Some(format!("limit {limit}")),
        SessionError::MalformedResponse { detail } | SessionError::DeliveryUncertain { detail } => {
            Some(detail.clone())
        }
        SessionError::RedirectNotAllowed { status }
        | SessionError::HttpStatus { status }
        | SessionError::Rejected { status, .. } => Some(format!("HTTP {status}")),
        SessionError::Unauthorized { reason } | SessionError::MessageDenied { reason } => {
            reason.clone()
        }
        SessionError::SessionNotFound { session_id } => Some(format!("session {session_id}")),
        SessionError::Transport(error) => Some(error.to_string()),
        SessionError::Auth(error) => auth_detail(error),
        _ => None,
    }
}

impl From<SessionError> for CoreError {
    fn from(error: SessionError) -> Self {
        Self::Session {
            kind: session_kind(&error),
            message: error.to_string(),
            detail: session_detail(&error),
            requires_sign_in: error.requires_sign_in(),
            delivery_uncertain: matches!(
                error.submission_outcome(),
                core::ledger::SubmissionOutcome::Uncertain
            ),
        }
    }
}

impl From<core::CoreError> for CoreError {
    fn from(error: core::CoreError) -> Self {
        use core::CoreError as C;
        match error {
            C::InvalidUrl { message } => Self::InvalidUrl { message },
            C::Transport(error) => error.into(),
            C::HttpStatus { status, body } => Self::HttpStatus {
                status,
                body: truncated(&body),
            },
            error @ C::Decode { .. } => Self::Decode {
                message: error.to_string(),
            },
            C::Auth(error) => error.into(),
            C::Oidc(error) => error.into(),
            C::Link(error) => error.into(),
            C::Watch(error) => Self::Watch {
                message: error.to_string(),
            },
            C::Sync(error) => Self::Sync {
                message: error.to_string(),
            },
            C::ConfigurationRead(error) => Self::ConfigurationRead {
                message: error.to_string(),
            },
            C::RowOps(error) => Self::RowOps {
                message: error.to_string(),
            },
            C::Settings(error) => Self::Settings {
                message: error.to_string(),
            },
            C::ManagedConfig(error) => Self::ManagedConfig {
                message: error.to_string(),
                ios_code: error.ios_code(),
                domain: error.domain().map(str::to_owned),
            },
            C::DeepLink(error) => Self::DeepLink {
                message: error.to_string(),
            },
            C::Notification(error) => Self::Notification {
                message: error.to_string(),
            },
        }
    }
}

pub(crate) fn core_error(error: impl Into<core::CoreError>) -> CoreError {
    error.into().into()
}

impl From<core::auth::SecureStoreError> for CoreError {
    fn from(error: core::auth::SecureStoreError) -> Self {
        Self::SecureStore {
            unavailable: matches!(error, core::auth::SecureStoreError::Unavailable { .. }),
            message: error.to_string(),
        }
    }
}

macro_rules! message_from {
    ($( $Src:path => $Variant:ident ),+ $(,)?) => {
        $(
            impl From<$Src> for CoreError {
                fn from(error: $Src) -> Self {
                    Self::$Variant { message: error.to_string() }
                }
            }
        )+
    };
}

message_from! {
    core::message_cache::CacheError => MessageCache,
    core::attachments::AttachmentError => Attachment,
    core::auth::EntropyError => Entropy,
}

impl From<DatabricksError> for CoreError {
    fn from(error: DatabricksError) -> Self {
        Self::Databricks {
            kind: databricks_kind(&error),
            requires_sign_in: matches!(
                error,
                DatabricksError::InvalidRefreshGrant
                    | DatabricksError::InvalidCredentialData
                    | DatabricksError::CredentialsChanged
                    | DatabricksError::ReauthenticationRequired
            ),
            message: error.user_message().unwrap_or_default(),
        }
    }
}
