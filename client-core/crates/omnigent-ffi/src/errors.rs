//! The one error type Swift sees. Every core error converts into it without losing its kind;
//! messages are the core's user-facing text and never carry credentials.

use omnigent_core as core;
use omnigent_core::SessionError;
use omnigent_core::auth::databricks::DatabricksError;
pub use omnigent_core::auth::errors::AuthFailure;
use omnigent_core::auth::errors::{HostedAuthError, OidcError};
use omnigent_core::realtime::{HydrationFailure, LinkError};

/// Longest server body kept in [`CoreError::HttpStatus`].
const MAX_BODY_CHARS: usize = 1_000;

/// Defines a `UniFFI` error-kind enum and a `const fn` mapping a core error onto it.
macro_rules! error_kind_map {
    (
        $(#[$meta:meta])*
        pub enum $Kind:ident => $fn_name:ident(&$Core:path) {
            $(
                $(#[$vmeta:meta])*
                $Variant:ident $( ($($t:tt)*) )? $( { $($s:tt)* } )? $( = $extra:tt )?,
            )*
        }
        $( leading { $( $pre_pat:pat => $PreVar:ident, )* } )?
    ) => {
        $(#[$meta])*
        pub enum $Kind {
            $(
                $(#[$vmeta])*
                $Variant,
            )*
        }

        const fn $fn_name(error: &$Core) -> $Kind {
            use $Core as Core;
            error_kind_map!(@match error, $Kind,
                [ $( $( $pre_pat => $Kind::$PreVar, )* )? ]
                $( $Variant $( ($($t)*) )? $( { $($s)* } )? $( = $extra )?, )*
            )
        }
    };
    (@match $error:ident, $Kind:ident, [ $($arms:tt)* ]) => {
        match $error {
            $($arms)*
        }
    };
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
        /// No network path.
        Offline { .. },
        /// Timed out.
        Timeout { .. },
        /// Cancelled.
        Cancelled,
        /// TLS failed.
        Tls { .. },
        /// Anything else.
        Other { .. },
    }
}

error_kind_map! {
    /// [`SessionError`]'s variants.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
    #[allow(
        missing_docs,
        reason = "each variant mirrors the SessionError variant of the same name"
    )]
    pub enum SessionErrorKind => session_kind(&SessionError) {
        NotConnected,
        InvalidIdentifier { .. },
        InvalidPageLimit { .. },
        InvalidPagination,
        MalformedResponse { .. },
        RedirectNotAllowed { .. },
        Unauthorized { .. },
        Forbidden,
        SessionNotFound { .. },
        HttpStatus { .. },
        Rejected { .. },
        Transport(_),
        Cancelled,
        DeliveryUncertain { .. },
        HostOffline { .. },
        StreamNotReady,
        ExecutionUnavailable { .. },
        MessageDenied { .. },
        ReadOnly,
        Offline,
        EmptyMessage,
        Busy,
        Archived,
        InvalidInput { .. },
        InvalidTitle,
        Decision(_),
        Configuration(_),
        Creation(_),
        Ledger(_),
        Draft(_),
        Upload(_),
        Auth(_),
        Sync(_),
        BrowserAction(_),
        Preview(_),
    }
}

error_kind_map! {
    /// [`HostedAuthError`]'s variants.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
    #[allow(
        missing_docs,
        reason = "each variant mirrors the HostedAuthError variant of the same name"
    )]
    pub enum AuthErrorKind => auth_kind(&HostedAuthError) {
        InvalidBaseUrl,
        NotConnected,
        UnsupportedAuthentication,
        IdentityUnavailable,
        IdentityMismatch,
        BrowserLoginExpired { .. },
        BrowserLoginRejected { .. },
        LoginUpgradeRequired { .. },
        MalformedResponse { .. },
        RedirectNotAllowed,
        Unauthorized { .. },
        Forbidden,
        AccountRefused { .. },
        HttpStatus { .. },
        Transport(_),
        CredentialExpired,
        InvalidCredentialRecord,
        Store(_),
        Entropy(_),
    }
}

error_kind_map! {
    /// [`OidcError`]'s variants.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
    #[allow(
        missing_docs,
        reason = "each variant mirrors the OidcError variant of the same name"
    )]
    pub enum OidcErrorKind => oidc_kind(&OidcError) {
        InvalidServerUrl,
        RedirectNotAccepted { .. },
        BrowserUnavailable { .. },
        InvalidCallback { .. },
        SignInRefused { .. },
        ExchangeFailed { .. },
        GrantExpired { .. },
        GrantRejected { .. },
        NoStoredGrant { .. },
        Network { .. },
        SessionRejected { .. },
        Store { .. },
        GrantNotSaved { .. },
        InvalidGrantRecord { .. },
        Cancelled,
    }
}

error_kind_map! {
    /// [`LinkError`]'s variants: why a realtime connection ended.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
    #[allow(
        missing_docs,
        reason = "each variant mirrors the LinkError variant of the same name"
    )]
    pub enum LinkErrorKind => link_kind(&LinkError) {
        HttpStatus { .. },
        UnexpectedContentType { .. },
        Connection(_),
        EndOfStream,
        Stalled { .. },
        Sse(_),
        MalformedEvent { .. },
        SocketClosed { .. },
        MalformedFrame { .. },
        SendFailed(_),
        Hydration(_),
        HostContract { .. },
        /// The stream or its snapshot answered 404: the session may no longer exist.
        NotFound = _,
    }
    leading {
        LinkError::HttpStatus { status: 404 }
            | LinkError::Hydration(HydrationFailure::HttpStatus { status: 404 }) => NotFound,
    }
}

error_kind_map! {
    /// `omnigent_core::auth::databricks::DatabricksError`'s variants.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
    #[allow(
        missing_docs,
        reason = "each variant mirrors the DatabricksError variant of the same name"
    )]
    pub enum DatabricksErrorKind => databricks_kind(&DatabricksError) {
        NotConfigured = _,
        InvalidClientId,
        InvalidRedirectUrl,
        InvalidWorkspace,
        RandomGenerationFailed(_),
        InvalidCallback,
        InvalidIssuer,
        InvalidDiscovery,
        AuthorizationDenied,
        AuthorizationFailed,
        LoginInProgress,
        BrowserUnavailable,
        AuthenticationFailed,
        NetworkUnavailable(_),
        TokenExchangeFailed { .. },
        InvalidRefreshGrant,
        InvalidTokenResponse,
        Storage(_),
        InvalidCredentialData,
        CredentialsChanged,
        InvalidSessionResponse,
        UnsafeRedirect,
        WorkspaceChanged,
        UnsafeCookie,
        MissingCookie,
        UnexpectedLanding,
        Rejected { .. },
        PresentationUnavailable,
        WorkspaceRequired,
        ReauthenticationRequired,
        RecoveryExhausted,
        SignOutIncomplete { .. },
        Cancelled,
    }
}

/// Every failure the core reports to the host, thrown by calls and carried by listener events.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum CoreError {
    /// The server URL was rejected before any request.
    #[error("{message}")]
    InvalidUrl {
        /// Why, for display.
        message: String,
    },
    /// The host transport failed.
    #[error("{message}")]
    Transport {
        /// The failure kind.
        kind: TransportErrorKind,
        /// Kind and host detail.
        message: String,
    },
    /// The server answered with an unexpected status.
    #[error("server answered HTTP {status}")]
    HttpStatus {
        /// HTTP status code.
        status: u16,
        /// The start of the response body, decoded lossily.
        body: String,
    },
    /// A response could not be decoded.
    #[error("{message}")]
    Decode {
        /// Decoder detail.
        message: String,
    },
    /// A session operation failed.
    #[error("{message}")]
    Session {
        /// The failure kind.
        kind: SessionErrorKind,
        /// For display.
        message: String,
        /// For logs; never a credential.
        detail: Option<String>,
        /// The connection ended; sign in again.
        requires_sign_in: bool,
        /// A write may have landed, and nothing sends it again once this is reported.
        delivery_uncertain: bool,
    },
    /// Hosted sign-in or identity confirmation failed.
    #[error("{message}")]
    Auth {
        /// The failure kind.
        kind: AuthErrorKind,
        /// What it means for the user.
        failure: AuthFailure,
        /// For display.
        message: String,
        /// For logs; never a credential.
        detail: Option<String>,
    },
    /// Native OIDC sign-in, refresh or sign-out failed.
    #[error("{message}")]
    Oidc {
        /// The failure kind.
        kind: OidcErrorKind,
        /// What it means for the user.
        failure: AuthFailure,
        /// For display.
        message: String,
    },
    /// A realtime connection failed for good.
    #[error("{message}")]
    Link {
        /// The failure kind.
        kind: LinkErrorKind,
        /// For display.
        message: String,
        /// The credentials were rejected; sign in again.
        requires_sign_in: bool,
    },
    /// The session-updates watch set was refused.
    #[error("{message}")]
    Watch {
        /// For display.
        message: String,
    },
    /// The conversation sync could not apply an event or history read.
    #[error("{message}")]
    Sync {
        /// For display.
        message: String,
    },
    /// A configuration read was not accepted.
    #[error("{message}")]
    ConfigurationRead {
        /// For display.
        message: String,
    },
    /// Row operations did not fit the rows they were applied to.
    #[error("{message}")]
    RowOps {
        /// For display.
        message: String,
    },
    /// Saved settings could not be read or written.
    #[error("{message}")]
    Settings {
        /// For display.
        message: String,
    },
    /// Managed (MDM) preferences are invalid.
    #[error("{message}")]
    ManagedConfig {
        /// For display.
        message: String,
        /// The iOS managed-app-configuration feedback code.
        ios_code: u16,
        /// The preference domain, when known.
        domain: Option<String>,
    },
    /// An `omnigent://` link was rejected.
    #[error("{message}")]
    DeepLink {
        /// For display.
        message: String,
    },
    /// A notification payload or scope was rejected.
    #[error("{message}")]
    Notification {
        /// For display.
        message: String,
    },
    /// The host's secure store failed.
    #[error("{message}")]
    SecureStore {
        /// For display.
        message: String,
        /// The device is locked.
        unavailable: bool,
    },
    /// The host could not supply random bytes.
    #[error("{message}")]
    Entropy {
        /// For display.
        message: String,
    },
    /// A file cannot be attached.
    #[error("{message}")]
    Attachment {
        /// For display.
        message: String,
    },
    /// A workspace file operation failed.
    #[error("{message}")]
    Workspace {
        /// The failure kind.
        kind: crate::workspace::WorkspaceErrorKind,
        /// The core's text, with the server's reason when it gave one.
        message: String,
        /// The connection ended; sign in again.
        requires_sign_in: bool,
    },
    /// A terminal REST call failed.
    #[error("{message}")]
    Terminal {
        /// The failure kind.
        kind: crate::terminal::TerminalErrorKind,
        /// For display.
        message: String,
        /// The connection ended; sign in again.
        requires_sign_in: bool,
    },
    /// A remote browser REST call or input failed.
    #[error("{message}")]
    RemoteBrowser {
        /// The failure kind.
        kind: crate::remote_browser::RemoteBrowserErrorKind,
        /// For display.
        message: String,
        /// The connection ended; sign in again.
        requires_sign_in: bool,
    },
    /// A Databricks workspace sign-in, token or refresh failed.
    #[error("{message}")]
    Databricks {
        /// The failure kind.
        kind: DatabricksErrorKind,
        /// For display. Empty for a cancellation, which shows no message.
        message: String,
        /// The saved grant is gone or changed; sign in again.
        requires_sign_in: bool,
    },
    /// A call the core cannot honour in its current state, for example an unknown sign-in
    /// attempt.
    #[error("{message}")]
    InvalidState {
        /// For display.
        message: String,
    },
    /// This device's saved copy of sessions could not be read or written, or was damaged and
    /// discarded. The message names the file's role and the cause, never what it holds.
    #[error("{message}")]
    MessageCache {
        /// For display and logs.
        message: String,
    },
}

impl CoreError {
    pub(crate) fn invalid_state(message: impl Into<String>) -> Self {
        Self::InvalidState {
            message: message.into(),
        }
    }

    /// Whether the server could not be reached: no network path, a timeout, or a gateway that
    /// answered for a server that is down. Never a reason to sign in again.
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

    /// Whether the user must sign in again.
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
            Self::Auth { failure, .. } | Self::Oidc { failure, .. } => {
                matches!(
                    failure,
                    AuthFailure::SignInRequired | AuthFailure::Expired | AuthFailure::EndedByServer
                )
            }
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
        SessionError::RedirectNotAllowed { status } | SessionError::HttpStatus { status } => {
            Some(format!("HTTP {status}"))
        }
        SessionError::Rejected { status, .. } => Some(format!("HTTP {status}")),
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
        match error {
            core::CoreError::InvalidUrl { message } => Self::InvalidUrl { message },
            core::CoreError::Transport(error) => error.into(),
            core::CoreError::HttpStatus { status, body } => Self::HttpStatus {
                status,
                body: truncated(&body),
            },
            error @ core::CoreError::Decode { .. } => Self::Decode {
                message: error.to_string(),
            },
            core::CoreError::Auth(error) => error.into(),
            core::CoreError::Oidc(error) => error.into(),
            core::CoreError::Link(error) => error.into(),
            core::CoreError::Watch(error) => Self::Watch {
                message: error.to_string(),
            },
            core::CoreError::Sync(error) => Self::Sync {
                message: error.to_string(),
            },
            core::CoreError::ConfigurationRead(error) => Self::ConfigurationRead {
                message: error.to_string(),
            },
            core::CoreError::RowOps(error) => Self::RowOps {
                message: error.to_string(),
            },
            core::CoreError::Settings(error) => Self::Settings {
                message: error.to_string(),
            },
            core::CoreError::ManagedConfig(error) => Self::ManagedConfig {
                message: error.to_string(),
                ios_code: error.ios_code(),
                domain: error.domain().map(str::to_owned),
            },
            core::CoreError::DeepLink(error) => Self::DeepLink {
                message: error.to_string(),
            },
            core::CoreError::Notification(error) => Self::Notification {
                message: error.to_string(),
            },
        }
    }
}

/// Converts any core error that `core::CoreError` absorbs.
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

impl From<core::message_cache::CacheError> for CoreError {
    fn from(error: core::message_cache::CacheError) -> Self {
        Self::MessageCache {
            message: error.to_string(),
        }
    }
}

impl From<core::attachments::AttachmentError> for CoreError {
    fn from(error: core::attachments::AttachmentError) -> Self {
        Self::Attachment {
            message: error.to_string(),
        }
    }
}

impl From<core::auth::EntropyError> for CoreError {
    fn from(error: core::auth::EntropyError) -> Self {
        Self::Entropy {
            message: error.to_string(),
        }
    }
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn session_errors_keep_kind_and_flags() {
        let error: CoreError = SessionError::DeliveryUncertain {
            detail: "lost".into(),
        }
        .into();
        let CoreError::Session {
            kind,
            delivery_uncertain,
            requires_sign_in,
            detail,
            ..
        } = error
        else {
            panic!("expected a session error");
        };
        assert_eq!(kind, SessionErrorKind::DeliveryUncertain);
        assert!(delivery_uncertain);
        assert!(!requires_sign_in);
        assert_eq!(detail.as_deref(), Some("lost"));

        let unauthorized: CoreError = SessionError::Unauthorized { reason: None }.into();
        assert!(unauthorized.requires_sign_in());
    }

    #[test]
    fn a_missing_session_reads_as_not_found_from_the_stream_or_its_snapshot() {
        for error in [
            LinkError::HttpStatus { status: 404 },
            LinkError::Hydration(HydrationFailure::HttpStatus { status: 404 }),
        ] {
            let error: CoreError = error.into();
            assert!(matches!(
                error,
                CoreError::Link {
                    kind: LinkErrorKind::NotFound,
                    ..
                }
            ));
        }
        let other: CoreError = LinkError::HttpStatus { status: 500 }.into();
        assert!(matches!(
            other,
            CoreError::Link {
                kind: LinkErrorKind::HttpStatus,
                ..
            }
        ));
    }

    #[test]
    fn link_errors_classify_sign_in() {
        let error: CoreError = LinkError::HttpStatus { status: 401 }.into();
        assert!(error.requires_sign_in());
        assert!(matches!(
            error,
            CoreError::Link {
                kind: LinkErrorKind::HttpStatus,
                ..
            }
        ));
    }

    #[test]
    fn auth_errors_keep_store_detail_out_of_the_message() {
        let error: CoreError = HostedAuthError::Store(core::auth::SecureStoreError::Unavailable {
            message: "errSecInteractionNotAllowed".into(),
        })
        .into();
        let CoreError::Auth {
            kind,
            message,
            detail,
            ..
        } = error
        else {
            panic!("expected an auth error");
        };
        assert_eq!(kind, AuthErrorKind::Store);
        assert!(message.contains("Keychain"), "{message}");
        assert!(
            detail
                .as_deref()
                .is_some_and(|detail| detail.contains("errSecInteractionNotAllowed"))
        );
    }

    #[test]
    fn http_status_bodies_are_bounded() {
        let error: CoreError = core::CoreError::HttpStatus {
            status: 500,
            body: "x".repeat(5_000),
        }
        .into();
        let CoreError::HttpStatus { body, .. } = error else {
            panic!("expected an HTTP status error");
        };
        assert_eq!(body.chars().count(), MAX_BODY_CHARS);
    }
}
