use crate::attachments::{DraftError, UploadError};
use crate::auth::errors::HostedAuthError;
use crate::config::session::ConfigurationError;
use crate::creation::CreationError;
use crate::decisions::resolve::DecisionError;
use crate::http::TransportError;
use crate::ledger::{LedgerError, SubmissionOutcome};
use crate::reconcile::SyncError;

client_enums! {
    #[derive(Debug, Clone, PartialEq, thiserror::Error)] pub enum SessionError => "Why a session operation failed." {
        #[error("Connect to the server before loading sessions.")] NotConnected,
        #[error("The session identifier is invalid. Refresh the session list.")] InvalidIdentifier { value: String },
        #[error("Request between 1 and 1,000 items per page.")] InvalidPageLimit { limit: u32 },
        #[error("The server returned an invalid page cursor. Refresh and try again.")] InvalidPagination,
        #[error("The server returned data this app could not read. Check the server version.")] MalformedResponse { detail: String },
        #[error("The server redirected this request. Use the direct API address.")] RedirectNotAllowed { status: u16 },
        #[error("Sign in again or provide a valid bearer token for this server.")] Unauthorized { reason: Option<String> },
        #[error("The server denied access to this resource.")] Forbidden,
        #[error("This session is no longer available.")] SessionNotFound { session_id: String },
        #[error("The server returned HTTP {status}. Check that it is running and try again.")] HttpStatus { status: u16 },
        #[error("{message}")] Rejected { status: u16, message: String },
        #[error("Could not reach the server ({0}). Check the address and network connection.")] Transport(TransportError),
        #[error("The request was cancelled.")] Cancelled,
        #[error("The server may have accepted this action, but confirmation was lost. Check the conversation before trying again.")] DeliveryUncertain { detail: String },
        #[error("Wait for the live connection to finish syncing before sending.")] StreamNotReady,
        #[error("{message}")] HostOffline { message: String },
        #[error("{reason}")] ExecutionUnavailable { reason: String },
        #[error("The server declined this message. Your draft has been preserved.")] MessageDenied { reason: Option<String> },
        #[error("You are offline, so this change was not made. Try again once the connection is back.")] Offline,
        #[error("You have read-only access to this session.")] ReadOnly,
        #[error("Write a message before sending.")] EmptyMessage,
        #[error("Wait for the reply or stop it before sending another message.")] Busy,
        #[error("Restore this session before sending a message.")] Archived,
        #[error("{reason}")] InvalidInput { reason: String },
        #[error("Use a session name between 1 and 120 characters.")] InvalidTitle,
        #[error("{0}")] Decision(DecisionError),
        #[error("{0}")] Configuration(ConfigurationError),
        #[error("{0}")] Creation(CreationError),
        #[error("{0}")] Ledger(LedgerError),
        #[error("{0}")] Draft(DraftError),
        #[error("{0}")] Upload(UploadError),
        #[error("{0}")] Auth(HostedAuthError),
        #[error("{0}")] Sync(SyncError),
        #[error("{0}")] BrowserAction(crate::client::browser::BrowserActionError),
        #[error("{0}")] Preview(crate::attachments::PreviewError),
    }
}

impl SessionError {
    /// Maps failures to [`SubmissionOutcome`] for the submission ledger.
    #[must_use]
    pub const fn submission_outcome(&self) -> SubmissionOutcome {
        match self {
            Self::DeliveryUncertain { .. } | Self::Creation(CreationError::Uncertain) => {
                SubmissionOutcome::Uncertain
            }
            Self::Upload(error) if error.is_uncertain() => SubmissionOutcome::Uncertain,
            _ => SubmissionOutcome::Rejected,
        }
    }

    /// Whether the connection ended and sign-in is required.
    #[must_use]
    pub const fn requires_sign_in(&self) -> bool {
        matches!(
            self,
            Self::Unauthorized { .. }
                | Self::NotConnected
                | Self::Upload(UploadError::Unauthorized)
                | Self::Auth(
                    HostedAuthError::Unauthorized { .. } | HostedAuthError::IdentityMismatch
                )
        )
    }
}

impl From<HostedAuthError> for SessionError {
    fn from(error: HostedAuthError) -> Self {
        match error {
            HostedAuthError::NotConnected => Self::NotConnected,
            HostedAuthError::Transport(TransportError::Cancelled) => Self::Cancelled,
            HostedAuthError::Transport(error) => Self::Transport(error),
            other => Self::Auth(other),
        }
    }
}

macro_rules! impl_from_error {
    ($($ty:ty => $variant:ident),+ $(,)?) => {
        $(
            impl From<$ty> for SessionError {
                fn from(error: $ty) -> Self {
                    Self::$variant(error)
                }
            }
        )+
    };
}

impl_from_error! {
    ConfigurationError => Configuration, CreationError => Creation, DecisionError => Decision,
    LedgerError => Ledger, DraftError => Draft, UploadError => Upload,
    crate::client::browser::BrowserActionError => BrowserAction, SyncError => Sync,
}
