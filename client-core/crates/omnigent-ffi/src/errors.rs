//! The one error type Swift sees; every core error converts into it without losing its kind.

use omnigent_core as core;
use omnigent_core::SessionError;
use omnigent_core::auth::databricks::DatabricksError;
pub use omnigent_core::auth::errors::AuthFailure;
use omnigent_core::auth::errors::{HostedAuthError, OidcError};
use omnigent_core::realtime::{HydrationFailure, LinkError};

const MAX_BODY_CHARS: usize = 1_000;

macro_rules! error_kind_map {
    ($(
        $(#[$meta:meta])*
        pub enum $Kind:ident => $fn_name:ident(&$Core:path) {
            $( $(#[$vmeta:meta])* $Variant:ident $( ($($t:tt)*) )? $( { $($s:tt)* } )? $( = $extra:tt )?, )*
        }
        $( leading { $( $pre_pat:pat => $PreVar:ident, )* } )?
    )+) => {
        $(
            $(#[$meta])* #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
            pub enum $Kind { $( $(#[$vmeta])* $Variant, )* }
            const fn $fn_name(error: &$Core) -> $Kind {
                use $Core as Core;
                error_kind_map!(@match error, $Kind,
                    [ $( $( $pre_pat => $Kind::$PreVar, )* )? ]
                    $( $Variant $( ($($t)*) )? $( { $($s)* } )? $( = $extra )?, )*
                )
            }
        )+
    };
    (@match $error:ident, $Kind:ident, [$($arms:tt)*]) => { match $error { $($arms)* } };
    (@match $error:ident, $Kind:ident, [$($arms:tt)*] $V:ident = _, $($rest:tt)*) => {
        error_kind_map!(@match $error, $Kind, [$($arms)*] $($rest)*)
    };
    (@match $error:ident, $Kind:ident, [$($arms:tt)*] $V:ident ($($t:tt)*), $($rest:tt)*) => {
        error_kind_map!(@match $error, $Kind, [$($arms)* Core::$V($($t)*) => $Kind::$V,] $($rest)*)
    };
    (@match $error:ident, $Kind:ident, [$($arms:tt)*] $V:ident {$($s:tt)*}, $($rest:tt)*) => {
        error_kind_map!(@match $error, $Kind, [$($arms)* Core::$V {$($s)*} => $Kind::$V,] $($rest)*)
    };
    (@match $error:ident, $Kind:ident, [$($arms:tt)*] $V:ident, $($rest:tt)*) => {
        error_kind_map!(@match $error, $Kind, [$($arms)* Core::$V => $Kind::$V,] $($rest)*)
    };
}
pub(crate) use error_kind_map;

error_kind_map! {
    pub enum TransportErrorKind => transport_kind(&core::http::TransportError) {
        Offline { .. }, Timeout { .. }, Cancelled, Tls { .. }, Other { .. },
    }
    pub enum SessionErrorKind => session_kind(&SessionError) {
        NotConnected, InvalidIdentifier { .. }, InvalidPageLimit { .. }, InvalidPagination,
        MalformedResponse { .. }, RedirectNotAllowed { .. }, Unauthorized { .. }, Forbidden,
        SessionNotFound { .. }, HttpStatus { .. }, Rejected { .. }, Transport(_), Cancelled,
        DeliveryUncertain { .. }, HostOffline { .. }, StreamNotReady, ExecutionUnavailable { .. },
        MessageDenied { .. }, ReadOnly, Offline, EmptyMessage, Busy, Archived, InvalidInput { .. },
        InvalidTitle, Decision(_), Configuration(_), Creation(_), Ledger(_), Draft(_), Upload(_),
        Auth(_), Sync(_), BrowserAction(_), Preview(_),
    }
    pub enum AuthErrorKind => auth_kind(&HostedAuthError) {
        InvalidBaseUrl, NotConnected, UnsupportedAuthentication, IdentityUnavailable,
        IdentityMismatch, BrowserLoginExpired { .. }, BrowserLoginRejected { .. },
        LoginUpgradeRequired { .. }, MalformedResponse { .. }, RedirectNotAllowed,
        Unauthorized { .. }, Forbidden, AccountRefused { .. }, HttpStatus { .. }, Transport(_),
        CredentialExpired, InvalidCredentialRecord, Store(_), Entropy(_),
    }
    pub enum OidcErrorKind => oidc_kind(&OidcError) {
        InvalidServerUrl, RedirectNotAccepted { .. }, BrowserUnavailable { .. },
        InvalidCallback { .. }, SignInRefused { .. }, ExchangeFailed { .. }, GrantExpired { .. },
        GrantRejected { .. }, NoStoredGrant { .. }, Network { .. }, SessionRejected { .. },
        Store { .. }, GrantNotSaved { .. }, InvalidGrantRecord { .. }, Cancelled,
    }
    pub enum LinkErrorKind => link_kind(&LinkError) {
        HttpStatus { .. }, UnexpectedContentType { .. }, Connection(_), EndOfStream, Stalled { .. },
        Sse(_), MalformedEvent { .. }, SocketClosed { .. }, MalformedFrame { .. }, SendFailed(_),
        Hydration(_), HostContract { .. }, NotFound = _,
    }
    leading {
        LinkError::HttpStatus { status: 404 }
            | LinkError::Hydration(HydrationFailure::HttpStatus { status: 404 }) => NotFound,
    }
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

macro_rules! core_error_enum {
    (@m [$($out:tt)*]) => {
        #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
        pub enum CoreError { $($out)* }
    };
    (@m [$($out:tt)*] #[error($fmt:literal)] $V:ident { $($f:ident : $t:ty),+ $(,)? } $(, $($rest:tt)*)?) => {
        core_error_enum!(@m [$($out)* #[error($fmt)] $V { $($f: $t),+ },] $($($rest)*)?);
    };
    (@m [$($out:tt)*] $V:ident { $($f:ident : $t:ty),+ $(,)? } $(, $($rest:tt)*)?) => {
        core_error_enum!(@m [$($out)* #[error("{message}")] $V { $($f: $t),+ },] $($($rest)*)?);
    };
    ($($body:tt)*) => { core_error_enum!(@m [] $($body)*); };
}

core_error_enum! {
    InvalidUrl { message: String },
    Transport { kind: TransportErrorKind, message: String },
    #[error("server answered HTTP {status}")]
    HttpStatus { status: u16, body: String },
    Decode { message: String },
    Session {
        kind: SessionErrorKind, message: String, detail: Option<String>,
        requires_sign_in: bool, delivery_uncertain: bool,
    },
    Auth { kind: AuthErrorKind, failure: AuthFailure, message: String, detail: Option<String> },
    Oidc { kind: OidcErrorKind, failure: AuthFailure, message: String },
    Link { kind: LinkErrorKind, message: String, requires_sign_in: bool },
    Watch { message: String },
    Sync { message: String },
    ConfigurationRead { message: String },
    RowOps { message: String },
    Settings { message: String },
    ManagedConfig { message: String, ios_code: u16, domain: Option<String> },
    DeepLink { message: String },
    Notification { message: String },
    SecureStore { message: String, unavailable: bool },
    Entropy { message: String },
    Attachment { message: String },
    Workspace { kind: crate::workspace::WorkspaceErrorKind, message: String, requires_sign_in: bool },
    Terminal { kind: crate::terminal::TerminalErrorKind, message: String, requires_sign_in: bool },
    RemoteBrowser { kind: crate::remote_browser::RemoteBrowserErrorKind, message: String, requires_sign_in: bool },
    Databricks { kind: DatabricksErrorKind, message: String, requires_sign_in: bool },
    InvalidState { message: String },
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
                requires_sign_in: r,
                ..
            }
            | Self::Link {
                requires_sign_in: r,
                ..
            }
            | Self::Workspace {
                requires_sign_in: r,
                ..
            }
            | Self::Terminal {
                requires_sign_in: r,
                ..
            }
            | Self::RemoteBrowser {
                requires_sign_in: r,
                ..
            }
            | Self::Databricks {
                requires_sign_in: r,
                ..
            } => *r,
            Self::Auth { failure, .. } | Self::Oidc { failure, .. } => matches!(
                failure,
                AuthFailure::SignInRequired | AuthFailure::Expired | AuthFailure::EndedByServer
            ),
            _ => false,
        }
    }
}

fn auth_detail(error: &HostedAuthError) -> Option<String> {
    use HostedAuthError as E;
    match error {
        E::BrowserLoginExpired { reason }
        | E::BrowserLoginRejected { reason, .. }
        | E::AccountRefused { reason, .. }
        | E::Unauthorized { reason } => reason.clone(),
        E::MalformedResponse { detail } => Some(detail.clone()),
        E::Transport(e) => Some(e.to_string()),
        E::Store(e) => Some(e.to_string()),
        E::Entropy(e) => Some(e.to_string()),
        E::HttpStatus { status } => Some(format!("HTTP {status}")),
        _ => None,
    }
}

fn session_detail(error: &SessionError) -> Option<String> {
    use SessionError as E;
    match error {
        E::InvalidIdentifier { value } => Some(format!("identifier {value:?}")),
        E::InvalidPageLimit { limit } => Some(format!("limit {limit}")),
        E::MalformedResponse { detail } | E::DeliveryUncertain { detail } => Some(detail.clone()),
        E::RedirectNotAllowed { status }
        | E::HttpStatus { status }
        | E::Rejected { status, .. } => Some(format!("HTTP {status}")),
        E::Unauthorized { reason } | E::MessageDenied { reason } => reason.clone(),
        E::SessionNotFound { session_id } => Some(format!("session {session_id}")),
        E::Transport(e) => Some(e.to_string()),
        E::Auth(e) => auth_detail(e),
        _ => None,
    }
}

macro_rules! impl_core_errors {
    ($( $Src:path => |$e:ident| $body:expr ),+ $(,)?) => {
        $(impl From<$Src> for CoreError {
            fn from($e: $Src) -> Self { $body }
        })+
    };
}

impl_core_errors! {
    core::http::TransportError => |e| Self::Transport { kind: transport_kind(&e), message: e.to_string() },
    HostedAuthError => |e| Self::Auth { kind: auth_kind(&e), failure: e.failure(), message: e.to_string(), detail: auth_detail(&e) },
    OidcError => |e| Self::Oidc { kind: oidc_kind(&e), failure: e.failure(), message: e.to_string() },
    LinkError => |e| Self::Link { kind: link_kind(&e), requires_sign_in: e.requires_sign_in(), message: e.to_string() },
    SessionError => |e| Self::Session {
        kind: session_kind(&e), message: e.to_string(), detail: session_detail(&e),
        requires_sign_in: e.requires_sign_in(),
        delivery_uncertain: matches!(e.submission_outcome(), core::ledger::SubmissionOutcome::Uncertain),
    },
    core::auth::SecureStoreError => |e| Self::SecureStore {
        unavailable: matches!(e, core::auth::SecureStoreError::Unavailable { .. }),
        message: e.to_string(),
    },
    core::message_cache::CacheError => |e| Self::MessageCache { message: e.to_string() },
    core::attachments::AttachmentError => |e| Self::Attachment { message: e.to_string() },
    core::auth::EntropyError => |e| Self::Entropy { message: e.to_string() },
    DatabricksError => |e| Self::Databricks {
        kind: databricks_kind(&e),
        requires_sign_in: matches!(
            e,
            DatabricksError::InvalidRefreshGrant | DatabricksError::InvalidCredentialData
                | DatabricksError::CredentialsChanged | DatabricksError::ReauthenticationRequired
        ),
        message: e.user_message().unwrap_or_default(),
    },
    core::CoreError => |e| {
        use core::CoreError as C;
        macro_rules! map_core {
            ($val:expr, fwd: [$($F:ident),+], msg: [$($M:ident),+]) => {
                match $val {
                    C::InvalidUrl { message } => Self::InvalidUrl { message },
                    C::HttpStatus { status, body } => Self::HttpStatus { status, body: body.chars().take(MAX_BODY_CHARS).collect() },
                    C::ManagedConfig(e) => Self::ManagedConfig { message: e.to_string(), ios_code: e.ios_code(), domain: e.domain().map(str::to_owned) },
                    $( C::$F(e) => e.into(), )+
                    $( C::$M(e) => Self::$M { message: e.to_string() }, )+
                    e @ C::Decode { .. } => Self::Decode { message: e.to_string() },
                }
            };
        }
        map_core!(e, fwd: [Transport, Auth, Oidc, Link], msg: [Watch, Sync, ConfigurationRead, RowOps, Settings, DeepLink, Notification])
    },
}

pub(crate) fn core_error(error: impl Into<core::CoreError>) -> CoreError {
    error.into().into()
}
