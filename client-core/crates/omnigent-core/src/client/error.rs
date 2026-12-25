use crate::attachments::{DraftError, UploadError};
use crate::auth::errors::HostedAuthError;
use crate::config::session::ConfigurationError;
use crate::creation::CreationError;
use crate::decisions::resolve::DecisionError;
use crate::http::TransportError;
use crate::ledger::{LedgerError, SubmissionOutcome};
use crate::macros::pub_enums;
use crate::reconcile::SyncError;

pub_enums! {
    #[derive(Debug, Clone, PartialEq, thiserror::Error)] pub enum SessionError => "Why a session operation failed." {
        #[error("Connect to the server before loading sessions.")] NotConnected => "No connection, or it ended (sign-out, a `401`, or a disconnect while in flight).",
        #[error("The session identifier is invalid. Refresh the session list.")] InvalidIdentifier { value: String => "The rejected value." } => "A session, host or other id that cannot be a path segment.",
        #[error("Request between 1 and 1,000 items per page.")] InvalidPageLimit { limit: u32 => "The rejected limit." } => "A page limit outside `1..=1000`.",
        #[error("The server returned an invalid page cursor. Refresh and try again.")] InvalidPagination => "An empty request cursor, or a page that claims more rows without a usable new cursor.",
        #[error("The server returned data this app could not read. Check the server version.")] MalformedResponse { detail: String => "What was wrong, for logs." } => "The body is not the shape the contract promises.",
        #[error("The server redirected this request. Use the direct API address.")] RedirectNotAllowed { status: u16 => "The 3xx status." } => "A 3xx on a read.",
        #[error("Sign in again or provide a valid bearer token for this server.")] Unauthorized { reason: Option<String> => "The server's `error` text, when present." } => "HTTP 401.",
        #[error("The server denied access to this resource.")] Forbidden => "HTTP 403.",
        #[error("This session is no longer available.")] SessionNotFound { session_id: String => "The session asked for." } => "HTTP 404 for a session-scoped read.",
        #[error("The server returned HTTP {status}. Check that it is running and try again.")] HttpStatus { status: u16 => "The status." } => "Any other unexpected status on a read.",
        #[error("{message}")] Rejected { status: u16 => "The status.", message: String => "The server's explanation, or a generic one." } => "A write the server definitely refused (a 4xx other than 401 and 403).",
        #[error("Could not reach the server ({0}). Check the address and network connection.")] Transport(TransportError) => "The host transport failed on a read, or made no connection for a write: nothing was sent.",
        #[error("The request was cancelled.")] Cancelled => "A read was cancelled.",
        #[error("The server may have accepted this action, but confirmation was lost. Check the conversation before trying again.")] DeliveryUncertain { detail: String => "What happened, for logs." } => "A write whose outcome is unknown.",
        #[error("Wait for the live connection to finish syncing before sending.")] StreamNotReady => "The session's live stream is not open and hydrated yet.",
        #[error("{message}")] HostOffline { message: String => "The server's explanation." } => "The session's host is offline (HTTP 503 `host_offline`).",
        #[error("{reason}")] ExecutionUnavailable { reason: String => "What to do about it." } => "The session cannot run a message now.",
        #[error("The server declined this message. Your draft has been preserved.")] MessageDenied { reason: Option<String> => "The server's reason, when given." } => "The server declined the message (a policy denial).",
        #[error("You are offline, so this change was not made. Try again once the connection is back.")] Offline => "The live link to the server is down, so a list-row edit was not attempted.",
        #[error("You have read-only access to this session.")] ReadOnly => "The caller cannot edit this session.",
        #[error("Write a message before sending.")] EmptyMessage => "Nothing to send.",
        #[error("Wait for the reply or stop it before sending another message.")] Busy => "Another configuration change for this session is in flight, or the session is busy.",
        #[error("Restore this session before sending a message.")] Archived => "The session is archived.",
        #[error("{reason}")] InvalidInput { reason: String => "What to fix." } => "A field the user entered cannot be sent.",
        #[error("Use a session name between 1 and 120 characters.")] InvalidTitle => "A title that is blank or longer than 120 characters.",
        #[error("{0}")] Decision(DecisionError) => "A decision answer that cannot be sent.",
        #[error("{0}")] Configuration(ConfigurationError) => "A configuration change that cannot be applied.",
        #[error("{0}")] Creation(CreationError) => "A session that cannot be (or may have been) created.",
        #[error("{0}")] Ledger(LedgerError) => "The submission ledger refused the send.",
        #[error("{0}")] Draft(DraftError) => "The attachment draft refused the operation.",
        #[error("{0}")] Upload(UploadError) => "An attachment upload failed or a reference cannot be sent.",
        #[error("{0}")] Auth(HostedAuthError) => "Connecting failed.",
        #[error("{0}")] Sync(SyncError) => "A history read could not be applied to the live conversation; reconnect the stream.",
        #[error("{0}")] BrowserAction(crate::client::browser::BrowserActionError) => "An agent browser action call failed.",
        #[error("{0}")] Preview(crate::attachments::PreviewError) => "An attachment cannot be previewed.",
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

impl_from_error!(
    ConfigurationError => Configuration,
    CreationError => Creation,
    DecisionError => Decision,
    LedgerError => Ledger,
    DraftError => Draft,
    UploadError => Upload,
    crate::client::browser::BrowserActionError => BrowserAction,
    SyncError => Sync,
);
