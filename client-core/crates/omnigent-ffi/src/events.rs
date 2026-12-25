//! Listener callback and granular events reported by the core.

use omnigent_core as core;
pub use omnigent_core::auth::mode::AuthenticationMode;
pub use omnigent_core::events::{ChangedFile as ChangedFileSummary, ChangedFilesUpdate};
pub use omnigent_core::notifications::route::NotificationKind;

use crate::decisions::DecisionCard;
use crate::errors::CoreError;
use crate::macros::{enum_from, ffi_enums, ffi_records, struct_from};
use crate::project_driver::ProjectFolderPaging;
use crate::sessions::{ProjectSortMode, ProjectSummary, SessionListChange};
use crate::terminal::{HarnessTerminal, TerminalRow};
use crate::transcript::{EventSection, JournalEntry, Row, SessionHeader, TranscriptChange};

#[uniffi::export(with_foreign)]
pub trait CoreListener: Send + Sync {
    fn on_event(&self, event: CoreEvent);
}

ffi_records! {
    [Clone, PartialEq, Eq]
    pub struct DatabricksChallenge {
        attempt_id: u64, authorize_url: String, callback_host: String, callback_path: String,
    }
    [Clone, PartialEq, Eq]
    pub struct BrowserLoginInfo { login_url: String, user_code: Option<String>, expires_at_ms: u64 }
    [Clone, PartialEq, Eq]
    pub struct OidcChallenge {
        attempt_id: u64, authorize_url: String, callback_scheme: String, redirect_uri: String,
    }
    [Clone, PartialEq, Eq]
    pub struct ConnectedServer {
        base_url: String, server_name: Option<String>, user_id: String, account_id: String,
        mode: AuthenticationMode,
    }
    [Clone, PartialEq, Eq]
    pub struct AttentionNotification {
        session_id: String, kind: NotificationKind, title: Option<String>, body: String,
    }
}

ffi_enums! {
    pub enum LinkState {
        Idle, Connecting, Live,
        Reconnecting { reason: CoreError, failures: u32, delay_ms: u64 },
        Closed, Stopped, Failed { error: CoreError },
    }
    pub enum SignInMethod {
        Password, Browser { redirect_uri: String }, LoopbackBrowser { path: String }, BrowserTicket,
        DatabricksWorkspace {
            workspace_host: String, loopback: bool, callback_host: String, callback_path: String,
        },
    }
    pub enum ConnectionPhase {
        Disconnected, Discovering { server_url: String },
        SignInRequired {
            base_url: String, server_name: Option<String>, mode: AuthenticationMode,
            methods: Vec<SignInMethod>, reason: Option<CoreError>,
        },
        SigningIn { base_url: String },
        AwaitingBrowserLogin { base_url: String, login: BrowserLoginInfo },
        Connecting { base_url: String }, Connected { server: ConnectedServer },
        Failed { server_url: String, error: CoreError },
    }
    pub enum ErrorScope { Connection, SessionList, Session { session_id: String }, Notifications }
    [Clone, PartialEq]
    pub enum CoreEvent {
        ConnectionChanged { phase: ConnectionPhase },
        UpdatesLinkChanged { state: LinkState },
        SessionListChanged { change: SessionListChange },
        SessionListLoaded,
        SessionListPagingChanged { has_more: bool, is_loading: bool },
        SessionLinkChanged { session_id: String, state: LinkState },
        SessionHydrated { session_id: String },
        HistoryPagingChanged { session_id: String, has_older: bool, is_loading: bool },
        TranscriptReset {
            session_id: String, revision: u64, rows: Vec<Row>, header: Option<SessionHeader>,
            sections: Vec<EventSection>, decisions: Vec<DecisionCard>,
        },
        TranscriptChanged { session_id: String, revision: u64, change: TranscriptChange },
        DecisionsChanged { session_id: String, decisions: Vec<DecisionCard> },
        SessionFailure { session_id: String, message: String },
        SessionClosed { session_id: String },
        SessionSuperseded { session_id: String, target_session_id: String },
        Notification { notification: AttentionNotification },
        BadgeChanged { session_ids: Vec<String> },
        UnreadChanged { session_ids: Vec<String> },
        MutedUnseenChanged { session_ids: Vec<String> },
        ChangedFiles { session_id: String, environment_id: String, update: ChangedFilesUpdate },
        SessionJournalAppended { session_id: String, entry: Option<JournalEntry> },
        CredentialRotated { expires_at_ms: Option<u64> },
        TerminalsChanged {
            session_id: String, terminals: Vec<TerminalRow>, harness: HarnessTerminal,
        },
        BrowserActionRequested {
            session_id: String, action_id: String, action: String, args_json: String,
        },
        HostsChanged, ProjectsChanged,
        ProjectsLoaded { projects: Vec<ProjectSummary>, sort_mode: ProjectSortMode },
        ProjectsFailed { error: CoreError },
        ProjectFoldersChanged { folders: Vec<ProjectFolderPaging> },
        ProjectFolderFailed { folder_id: String, error: CoreError },
        OfflineChanged { server_url: Option<String> },
        SavedListShown { server_url: Option<String>, viewer_id: Option<String> },
        SessionOfflineChanged { session_id: String, offline: bool },
        UnknownUpdate { frame_type: String },
        Error { scope: ErrorScope, error: CoreError },
    }
}

enum_from!(core::realtime::ConnectionState => LinkState {
    unit: [Idle, Connecting, Live, Closed, Stopped],
    S::Reconnecting { reason, failures, delay_ms } =>
        Self::Reconnecting { reason: reason.into(), failures, delay_ms },
    S::Failed { error } => Self::Failed { error: error.into() },
});

struct_from!(core::notifications::attention::AttentionNotification => AttentionNotification {
    same: [session_id, kind, title],
    pre(n): { body: n.default_body().to_owned() },
});
