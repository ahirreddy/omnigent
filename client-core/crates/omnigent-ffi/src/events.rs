//! Listener callback and granular events reported by the core.

use omnigent_core as core;
pub use omnigent_core::auth::mode::AuthenticationMode;
pub use omnigent_core::events::{ChangedFile as ChangedFileSummary, ChangedFilesUpdate};
pub use omnigent_core::notifications::route::NotificationKind;

use crate::decisions::DecisionCard;
use crate::errors::CoreError;
use crate::macros::ffi_records;
use crate::project_driver::ProjectFolderPaging;
use crate::sessions::{ProjectSortMode, ProjectSummary, SessionListChange};
use crate::terminal::{HarnessTerminal, TerminalRow};
use crate::transcript::{EventSection, JournalEntry, Row, SessionHeader, TranscriptChange};

/// Receives every [`CoreEvent`] in order on a background thread.
#[uniffi::export(with_foreign)]
pub trait CoreListener: Send + Sync {
    /// Handles one event.
    fn on_event(&self, event: CoreEvent);
}

/// The state of one realtime connection.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror realtime connection states")]
pub enum LinkState {
    Idle,
    Connecting,
    Live,
    Reconnecting {
        reason: CoreError,
        failures: u32,
        delay_ms: u64,
    },
    Closed,
    Stopped,
    Failed {
        error: CoreError,
    },
}

/// How the app may sign in to a server.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(
    missing_docs,
    reason = "variants describe sign-in options and their parameters"
)]
pub enum SignInMethod {
    Password,
    Browser {
        redirect_uri: String,
    },
    LoopbackBrowser {
        path: String,
    },
    BrowserTicket,
    DatabricksWorkspace {
        workspace_host: String,
        loopback: bool,
        callback_host: String,
        callback_path: String,
    },
}

ffi_records! {
    /// A Databricks workspace sign-in challenge for the host to present.
    [Clone, PartialEq, Eq]
    pub struct DatabricksChallenge {
        attempt_id: u64, authorize_url: String, callback_host: String, callback_path: String,
    }
    /// A browser-ticket sign-in waiting for approval.
    [Clone, PartialEq, Eq]
    pub struct BrowserLoginInfo {
        login_url: String, user_code: Option<String>, expires_at_ms: u64,
    }
    /// A native OIDC sign-in challenge for the host to present.
    [Clone, PartialEq, Eq]
    pub struct OidcChallenge {
        attempt_id: u64, authorize_url: String, callback_scheme: String, redirect_uri: String,
    }
    /// The server the core is connected to.
    [Clone, PartialEq, Eq]
    pub struct ConnectedServer {
        base_url: String, server_name: Option<String>, user_id: String, account_id: String,
        mode: AuthenticationMode,
    }
    /// A notification to show now.
    [Clone, PartialEq, Eq]
    pub struct AttentionNotification {
        session_id: String, kind: NotificationKind, title: Option<String>, body: String,
    }
}

/// Where the connection to a server stands.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(
    missing_docs,
    reason = "variants represent connection lifecycle phases"
)]
pub enum ConnectionPhase {
    Disconnected,
    Discovering {
        server_url: String,
    },
    SignInRequired {
        base_url: String,
        server_name: Option<String>,
        mode: AuthenticationMode,
        methods: Vec<SignInMethod>,
        reason: Option<CoreError>,
    },
    SigningIn {
        base_url: String,
    },
    AwaitingBrowserLogin {
        base_url: String,
        login: BrowserLoginInfo,
    },
    Connecting {
        base_url: String,
    },
    Connected {
        server: ConnectedServer,
    },
    Failed {
        server_url: String,
        error: CoreError,
    },
}

/// Where an error came from.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants name the failing subsystem")]
pub enum ErrorScope {
    Connection,
    SessionList,
    Session { session_id: String },
    Notifications,
}

/// A change the app should apply, delivered in order.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
#[allow(
    missing_docs,
    reason = "event variants and payloads mirror the core event stream"
)]
pub enum CoreEvent {
    ConnectionChanged {
        phase: ConnectionPhase,
    },
    UpdatesLinkChanged {
        state: LinkState,
    },
    SessionListChanged {
        change: SessionListChange,
    },
    SessionListLoaded,
    SessionListPagingChanged {
        has_more: bool,
        is_loading: bool,
    },
    SessionLinkChanged {
        session_id: String,
        state: LinkState,
    },
    SessionHydrated {
        session_id: String,
    },
    HistoryPagingChanged {
        session_id: String,
        has_older: bool,
        is_loading: bool,
    },
    TranscriptReset {
        session_id: String,
        revision: u64,
        rows: Vec<Row>,
        header: Option<SessionHeader>,
        sections: Vec<EventSection>,
        decisions: Vec<DecisionCard>,
    },
    TranscriptChanged {
        session_id: String,
        revision: u64,
        change: TranscriptChange,
    },
    DecisionsChanged {
        session_id: String,
        decisions: Vec<DecisionCard>,
    },
    SessionFailure {
        session_id: String,
        message: String,
    },
    SessionClosed {
        session_id: String,
    },
    SessionSuperseded {
        session_id: String,
        target_session_id: String,
    },
    Notification {
        notification: AttentionNotification,
    },
    BadgeChanged {
        session_ids: Vec<String>,
    },
    UnreadChanged {
        session_ids: Vec<String>,
    },
    MutedUnseenChanged {
        session_ids: Vec<String>,
    },
    ChangedFiles {
        session_id: String,
        environment_id: String,
        update: ChangedFilesUpdate,
    },
    SessionJournalAppended {
        session_id: String,
        entry: Option<JournalEntry>,
    },
    CredentialRotated {
        expires_at_ms: Option<u64>,
    },
    TerminalsChanged {
        session_id: String,
        terminals: Vec<TerminalRow>,
        harness: HarnessTerminal,
    },
    BrowserActionRequested {
        session_id: String,
        action_id: String,
        action: String,
        args_json: String,
    },
    HostsChanged,
    ProjectsChanged,
    ProjectsLoaded {
        projects: Vec<ProjectSummary>,
        sort_mode: ProjectSortMode,
    },
    ProjectsFailed {
        error: CoreError,
    },
    ProjectFoldersChanged {
        folders: Vec<ProjectFolderPaging>,
    },
    ProjectFolderFailed {
        folder_id: String,
        error: CoreError,
    },
    OfflineChanged {
        server_url: Option<String>,
    },
    SavedListShown {
        server_url: Option<String>,
        viewer_id: Option<String>,
    },
    SessionOfflineChanged {
        session_id: String,
        offline: bool,
    },
    UnknownUpdate {
        frame_type: String,
    },
    Error {
        scope: ErrorScope,
        error: CoreError,
    },
}

impl From<core::realtime::ConnectionState> for LinkState {
    fn from(state: core::realtime::ConnectionState) -> Self {
        use core::realtime::ConnectionState as S;
        match state {
            S::Idle => Self::Idle,
            S::Connecting => Self::Connecting,
            S::Live => Self::Live,
            S::Reconnecting {
                reason,
                failures,
                delay_ms,
            } => Self::Reconnecting {
                reason: reason.into(),
                failures,
                delay_ms,
            },
            S::Closed => Self::Closed,
            S::Stopped => Self::Stopped,
            S::Failed { error } => Self::Failed {
                error: error.into(),
            },
        }
    }
}

impl From<core::notifications::attention::AttentionNotification> for AttentionNotification {
    fn from(notification: core::notifications::attention::AttentionNotification) -> Self {
        Self {
            body: notification.default_body().to_owned(),
            session_id: notification.session_id,
            kind: notification.kind,
            title: notification.title,
        }
    }
}
