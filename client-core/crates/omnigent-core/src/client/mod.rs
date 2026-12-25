//! Client core owning session state and REST operations over [`HttpTransport`].

#![allow(
    clippy::significant_drop_tightening,
    reason = "each operation applies its state changes under one guard so they land atomically"
)]
#![allow(
    clippy::future_not_send,
    reason = "Send-ness follows the host transport; WASM transports are !Send by design"
)]
#![allow(
    clippy::missing_errors_doc,
    reason = "SessionError documents failure modes centrally"
)]
#![allow(
    missing_docs,
    reason = "self-describing record fields and enum variants"
)]
#![allow(
    clippy::redundant_pub_crate,
    reason = "crate-internal helpers of private modules; pub trips unreachable_pub"
)]
#![allow(
    clippy::struct_excessive_bools,
    reason = "records mirror independent wire flags one to one"
)]
#![cfg_attr(
    test,
    allow(clippy::too_many_lines, reason = "consolidated test cases")
)]

macro_rules! dispatch {
    ($this:expr, $expr:expr) => {{
        let result = $expr;
        $this.dispatch();
        result
    }};
}

macro_rules! dispatched {
    ($this:expr, { $($body:tt)* }) => {
        dispatch!($this, async { $($body)* }.await)
    };
}

macro_rules! client_enums {
    ($($tt:tt)*) => {
        $crate::macros::pub_enums! { $($tt)* }
    };
}

macro_rules! json_fields {
    ($($k:literal => $v:expr),* $(,)?; $($ok:literal => $ov:expr),* $(,)?) => {{
        let mut map = ::serde_json::Map::new();
        $(map.insert($k.to_owned(), ::serde_json::json!($v));)*
        $(if let Some(v) = $ov { map.insert($ok.to_owned(), ::serde_json::json!(v)); })*
        map
    }};
    ($($k:literal => $v:expr),* $(,)?) => { json_fields!($($k => $v),*; ) };
}

macro_rules! json_map {
    ($($tt:tt)*) => { ::serde_json::Value::Object(json_fields!($($tt)*)) };
}

macro_rules! is_any {
    ($val:expr; $($pat:pat),+ $(,)?) => {
        matches!($val, $($pat)|+)
    };
}

macro_rules! decode_obj {
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* }) => { Ok::<_, String>($($ty)::+ { $($out)* }) };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } ..$rest:expr $(,)?) => { Ok::<_, String>($($ty)::+ { $($out)* ..$rest }) };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } = $field:ident $(, $($tail:tt)*)?) => {
        decode_obj!(@init $obj; $($ty)::+; { $($out)* $field, } $($($tail)*)?)
    };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } $field:ident = $expr:expr $(, $($tail:tt)*)?) => {
        decode_obj!(@init $obj; $($ty)::+; { $($out)* $field: $expr, } $($($tail)*)?)
    };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } $field:ident : $method:ident ($($arg:expr),+ $(,)?) $(, $($tail:tt)*)?) => {
        decode_obj!(@init $obj; $($ty)::+; { $($out)* $field: $obj.$method($($arg),+)?, } $($($tail)*)?)
    };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } $field:ident : $method:ident $(, $($tail:tt)*)?) => {
        decode_obj!(@init $obj; $($ty)::+; { $($out)* $field: $obj.$method(stringify!($field))?, } $($($tail)*)?)
    };
    ($obj:expr => $($ty:ident)::+ { $($body:tt)* }) => {
        decode_obj!(@init $obj; $($ty)::+; {} $($body)*)
    };
}

pub mod agent_costs;
pub mod agent_info;
pub mod agent_tree;
mod attachment_previews;
pub mod automations;
pub mod branding;
pub mod browser;
pub mod browser_target;
pub mod comments;
pub mod configure;
pub mod create;
mod create_nested;
mod custom_agents;
pub mod databricks_session;
mod error;
pub mod events;
pub mod execution_logs;
mod export;
pub mod extension_reads;
mod external_send;
mod families;
pub mod fork;
pub mod gadgets;
pub mod harness_inventory;
mod harness_setup;
pub mod host_switch;
pub mod html_comments;
mod hydration;
pub mod import_review;
pub mod inbox;
pub mod inbox_items;
mod intent_lanes;
pub mod items;
mod journal;
pub(crate) mod json;
pub mod mcp_tools;
pub mod paired_workspace;
pub mod pdf_comments;
pub mod pending_pull_request_review;
pub mod pin_order;
pub mod policy_registry;
pub mod proactive_agent;
pub mod project_repository;
pub mod project_settings;
pub mod projects;
pub mod pull_request_detail;
pub mod pull_request_discovery;
pub mod pull_request_edits;
pub mod pull_request_lifecycle;
pub mod pull_request_publication;
pub mod pull_request_queue;
pub mod pull_requests;
mod recovery;
mod remote_browsers;
mod requests;
pub mod rewind;
mod routing;
mod sandbox;
mod sandbox_operations;
mod send_receipts;
pub mod server_admin;
mod session_actions;
pub mod session_mcp;
mod session_mcp_rows;
pub mod session_search;
pub mod session_tools;
pub mod sessions;
pub mod share;
pub mod sidebar_snapshot;
mod skills;
pub mod stream_log;
mod terminals;
pub mod usage;
pub mod user_settings;
mod workflows;
pub mod workspace_comparison;
mod workspace_connect;
pub mod workspace_file_link;
mod workspace_pull_request_images;
mod workspace_pull_request_writes;
mod workspace_pull_requests;

use std::collections::{BTreeMap, BTreeSet};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

pub use error::SessionError;
use events::ChangedFilesUpdate;
pub use routing::{SLICE_KEY_HEADER, SLICE_KEY_QUERY};
use sessions::SessionSummary;

use crate::attachments::{AttachmentDraftStore, DraftKey, FilesystemAttachments};
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::hosted::{ConnectedServer, HostedConnection};
use crate::auth::mode::ServerInfo;
use crate::discovery::{ServerDiscovery, discovery_from_response, manifest_request};
use crate::error::CoreError;
use crate::http::HttpTransport;
use crate::intents::{IntentLedger, IntentTimer};
use crate::ledger::SubmissionLedger;
use crate::server_url;

/// Host policy for the core.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CoreConfig {
    /// Whether to accept `http://` server URLs.
    pub allows_insecure_http: bool,
}

client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum ClientEvent => "UI change event emitted in order after state updates." {
        ConnectionChanged { connected: bool },
        SessionsChanged { sessions: Vec<SessionSummary> },
        SessionsRemoved { ids: Vec<String> },
        InventoryInvalidated,
        HydrationRequested { session_id: String },
        ChangedFiles { session_id: String, environment_id: String, update: ChangedFilesUpdate },
        IntentTimerRequested { timer: IntentTimer },
        TurnExpected { session_id: String, expectation: u64 },
        TurnExpectationEnded { session_id: String, expectation: u64 },
    }
}

/// Non-blocking listener for [`ClientEvent`]s.
pub trait ClientListener: Send + Sync {
    /// Handles one event.
    fn on_event(&self, event: ClientEvent);
}

/// Registration identifier from [`ClientCore::subscribe`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct SubscriptionId(u64);

impl SubscriptionId {
    /// Raw id for FFI mirrors.
    #[must_use]
    pub const fn get(self) -> u64 {
        self.0
    }
}

#[derive(Debug, Default)]
struct State {
    connection: Option<HostedConnection>,
    connected: Option<ConnectedServer>,
    server_pages_reads: u64,
    info_read: std::sync::Weak<requests::InfoRead>,
    bearer_revision: u64,
    epoch: u64,
    summaries: BTreeMap<String, SessionSummary>,
    metadata_epochs: BTreeMap<String, u64>,
    removal_epochs: BTreeMap<String, u64>,
    metadata_revision: u64,
    revision: u64,
    live_sessions: BTreeSet<String>,
    awaiting_first_message: BTreeSet<String>,
    unlisted_creations: BTreeSet<String>,
    first_message_titles: BTreeMap<String, String>,
    configuration_mutations: BTreeSet<String>,
    changed_files: BTreeMap<(String, String), ChangedFilesFetch>,
    ledger: SubmissionLedger,
    send_receipts: BTreeMap<DraftKey, send_receipts::SendReceipt>,
    intents: IntentLedger,
    link_watched: bool,
    link_down: bool,
    link_returns: u64,
    drafts: AttachmentDraftStore,
    attachment_policy: FilesystemAttachments,
    composer: BTreeMap<(String, String), String>,
    turn_expectations: u64,
    events: Vec<ClientEvent>,
    routing: routing::ReplicaRouting,
    side_chats: BTreeSet<String>,
    stream_logs: BTreeMap<String, stream_log::StreamLog>,
    background_titles_off: bool,
    workspace_pull_requests: workspace_pull_requests::PageRoutes,
}

#[derive(Debug, Default, Clone, Copy)]
struct ChangedFilesFetch {
    epoch: u64,
    in_flight: bool,
}

impl State {
    fn reset_connection_state(&mut self) {
        self.epoch = self.epoch.wrapping_add(1);
        self.connected = None;
        self.info_read = std::sync::Weak::new();
        self.link_watched = false;
        self.link_down = false;
        self.summaries.clear();
        self.metadata_epochs.clear();
        self.removal_epochs.clear();
        self.configuration_mutations.clear();
        self.changed_files.clear();
        self.workspace_pull_requests = workspace_pull_requests::PageRoutes::default();
        self.live_sessions.clear();
        self.awaiting_first_message.clear();
        self.unlisted_creations.clear();
        self.first_message_titles.clear();
        self.routing = routing::ReplicaRouting::default();
        self.side_chats.clear();
        self.attachment_policy = FilesystemAttachments::default();
    }

    fn end_turn_expectation(&mut self, session_id: &str, expectation: u64) {
        self.events.push(ClientEvent::TurnExpectationEnded {
            session_id: session_id.to_owned(),
            expectation,
        });
    }

    fn take_events(&mut self) -> Vec<ClientEvent> {
        let mut events = std::mem::take(&mut self.events);
        if self.side_chats.is_empty() && self.intents.is_empty() {
            return events;
        }
        for event in &mut events {
            if let ClientEvent::SessionsChanged { sessions } = event {
                sessions.retain(|summary| !self.side_chats.contains(&summary.id));
                *sessions = self.shown_rows(std::mem::take(sessions));
            }
        }
        events.retain(|event| {
            !matches!(event, ClientEvent::SessionsChanged { sessions } if sessions.is_empty())
        });
        events
    }

    fn routes_by_host(&self) -> bool {
        self.connection
            .as_ref()
            .is_some_and(|connection| connection.endpoint().routes_by_host())
    }

    fn is_connected(&self) -> bool {
        self.connection
            .as_ref()
            .is_some_and(HostedConnection::is_connected)
    }

    fn metadata_epoch(&self, id: &str) -> u64 {
        self.metadata_epochs.get(id).copied().unwrap_or(0)
    }

    fn bump_metadata_epoch(&mut self, id: &str) {
        let epoch = self.metadata_epochs.entry(id.to_owned()).or_insert(0);
        *epoch = epoch.wrapping_add(1);
    }

    fn remove_summary(&mut self, id: &str) {
        self.bump_metadata_epoch(id);
        self.removal_epochs
            .insert(id.to_owned(), self.metadata_epoch(id));
        self.summaries.remove(id);
        self.drop_intents(id);
    }

    fn record_summary(&mut self, mut summary: SessionSummary) -> SessionSummary {
        if let Some(title) = self.first_message_titles.get(&summary.id) {
            if summary.title == crate::reconcile::UNTITLED_SESSION {
                summary.title.clone_from(title);
            } else if summary.title != *title {
                self.first_message_titles.remove(&summary.id);
            }
        }
        let changed = self.summaries.get(&summary.id).is_none_or(|previous| {
            previous.configuration != summary.configuration
                || previous.status != summary.status
                || previous.is_read_only != summary.is_read_only
                || previous.is_archived != summary.is_archived
        });
        if changed {
            self.bump_metadata_epoch(&summary.id);
        }
        self.metadata_revision = self.metadata_revision.wrapping_add(1);
        summary.configuration_revision = Some(self.metadata_revision);
        summary
    }

    fn cache_summary(&mut self, summary: &SessionSummary) {
        self.summaries.insert(summary.id.clone(), summary.clone());
    }

    pub(super) fn record_created_session(
        &mut self,
        id: String,
        decoded: Option<sessions::DecodedSnapshot>,
        awaiting_first_message: bool,
    ) -> crate::creation::CreationReceipt {
        let summary = decoded.and_then(|decoded| {
            let epoch = self.metadata_epoch(&id);
            self.accept_projection(&decoded.projection, epoch).ok()
        });
        if let Some(summary) = &summary {
            self.events.push(ClientEvent::SessionsChanged {
                sessions: vec![summary.clone()],
            });
        }
        self.events.push(ClientEvent::InventoryInvalidated);
        if awaiting_first_message {
            self.awaiting_first_message.insert(id.clone());
        }
        self.unlisted_creations.insert(id.clone());
        crate::creation::CreationReceipt {
            session_id: id,
            summary,
        }
    }

    fn scope(&self) -> Result<String, SessionError> {
        self.scope_id().ok_or(SessionError::NotConnected)
    }

    fn scope_id(&self) -> Option<String> {
        self.connected
            .as_ref()
            .map(|server| server.scope.account_id())
    }

    fn authentication_failed(&mut self) {
        if let Some(connection) = self.connection.as_mut() {
            connection.disconnect();
        }
        self.reset_connection_state();
        self.events
            .push(ClientEvent::ConnectionChanged { connected: false });
    }
}

/// Client core generic over the host transport.
#[derive(Debug)]
pub struct ClientCore<T> {
    transport: T,
    config: CoreConfig,
    submission_seed: Option<u64>,
    state: Mutex<State>,
    listeners: Mutex<Listeners>,
    timezone: Mutex<Option<String>>,
    native_browser_relay: Mutex<Option<bool>>,
}

const TIMEZONE_HEADER: &str = "X-Omnigent-Timezone";

#[derive(Default)]
struct Listeners {
    next_id: u64,
    entries: Vec<(SubscriptionId, Arc<dyn ClientListener>)>,
}

impl std::fmt::Debug for Listeners {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Listeners")
            .field("next_id", &self.next_id)
            .field("count", &self.entries.len())
            .finish()
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    // A poisoned lock means an earlier panic; the state itself is still consistent because no
    // method leaves it half-updated across a panic point.
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl<T: HttpTransport> ClientCore<T> {
    /// Creates a core using `transport`.
    pub fn new(transport: T, config: CoreConfig) -> Self {
        Self {
            transport,
            config,
            submission_seed: None,
            state: Mutex::new(State::default()),
            listeners: Mutex::new(Listeners::default()),
            timezone: Mutex::new(None),
            native_browser_relay: Mutex::new(None),
        }
    }

    /// Sets a random per-client seed for stable outgoing message ids.
    #[must_use]
    pub const fn with_submission_seed(mut self, seed: u64) -> Self {
        self.submission_seed = Some(seed);
        self
    }

    /// Policy this core was created with.
    pub const fn config(&self) -> CoreConfig {
        self.config
    }

    /// Sets the device IANA time zone sent with session creates.
    pub fn set_timezone(&self, timezone: Option<&str>) {
        let valid = timezone.filter(|zone| {
            !zone.is_empty()
                && zone.len() <= 64
                && zone
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || b"/_+-".contains(&byte))
        });
        *lock(&self.timezone) = valid.map(str::to_owned);
    }

    /// Time zone sent with session creates, if any.
    pub fn timezone(&self) -> Option<String> {
        lock(&self.timezone).clone()
    }

    /// Host transport.
    pub const fn transport(&self) -> &T {
        &self.transport
    }

    /// Normalizes `server_url` and reads the server manifest.
    pub async fn discover_server(&self, server_url: &str) -> Result<ServerDiscovery, CoreError> {
        let url = server_url::normalize(server_url, self.config.allows_insecure_http).map_err(
            |error| CoreError::InvalidUrl {
                message: error.to_string(),
            },
        )?;
        discovery_from_response(&url, &self.transport.send(manifest_request(&url)).await?)
    }

    /// Registers `listener` for future [`ClientEvent`]s.
    pub fn subscribe(&self, listener: Arc<dyn ClientListener>) -> SubscriptionId {
        let mut listeners = lock(&self.listeners);
        let id = SubscriptionId(listeners.next_id);
        listeners.next_id = listeners.next_id.wrapping_add(1);
        listeners.entries.push((id, listener));
        id
    }

    /// Removes a registration and returns whether it existed.
    pub fn unsubscribe(&self, id: SubscriptionId) -> bool {
        let mut listeners = lock(&self.listeners);
        let before = listeners.entries.len();
        listeners.entries.retain(|(entry, _)| *entry != id);
        listeners.entries.len() != before
    }

    /// Count of registered listeners.
    pub fn listener_count(&self) -> usize {
        lock(&self.listeners).entries.len()
    }

    fn dispatch(&self) {
        let events = lock(&self.state).take_events();
        if events.is_empty() {
            return;
        }
        let listeners: Vec<Arc<dyn ClientListener>> = lock(&self.listeners)
            .entries
            .iter()
            .map(|(_, listener)| Arc::clone(listener))
            .collect();
        for event in events {
            for listener in &listeners {
                listener.on_event(event.clone());
            }
        }
    }

    /// Connects and confirms identity, replacing any previous connection.
    pub async fn connect(
        &self,
        endpoint: ServerEndpoint,
        bearer: Option<SecretString>,
        expected_user_id: Option<String>,
    ) -> Result<ConnectedServer, SessionError> {
        self.connect_knowing(endpoint, bearer, expected_user_id, None)
            .await
    }

    /// Connects using a recently fetched `/v1/info` body to avoid an extra round trip.
    pub async fn connect_knowing(
        &self,
        endpoint: ServerEndpoint,
        bearer: Option<SecretString>,
        expected_user_id: Option<String>,
        info: Option<ServerInfo>,
    ) -> Result<ConnectedServer, SessionError> {
        let connection = HostedConnection::new(endpoint, bearer, expected_user_id)?;
        dispatch!(self, self.run_connect(connection, info).await)
    }

    /// Reconnects with the current connection credentials and pinned identity.
    pub async fn reconnect(&self) -> Result<ConnectedServer, SessionError> {
        let connection = lock(&self.state)
            .connection
            .take()
            .ok_or(SessionError::NotConnected)?;
        dispatch!(self, self.run_connect(connection, None).await)
    }

    async fn run_connect(
        &self,
        mut connection: HostedConnection,
        info: Option<ServerInfo>,
    ) -> Result<ConnectedServer, SessionError> {
        let epoch = {
            let mut state = lock(&self.state);
            let was_connected = state.is_connected();
            state.connection = None;
            state.reset_connection_state();
            if was_connected {
                state
                    .events
                    .push(ClientEvent::ConnectionChanged { connected: false });
            }
            state.epoch
        };
        let result = connection.connect_knowing(&self.transport, info).await;
        let mut state = lock(&self.state);
        if state.epoch != epoch {
            return Err(SessionError::NotConnected);
        }
        state.connection = Some(connection);
        let server = result?;
        state.connected = Some(server.clone());
        state
            .events
            .push(ClientEvent::ConnectionChanged { connected: true });
        Ok(server)
    }

    /// Ends the current connection and clears connection-scoped state.
    pub fn disconnect(&self) {
        {
            let mut state = lock(&self.state);
            let was_connected = state.is_connected();
            if let Some(connection) = state.connection.as_mut() {
                connection.disconnect();
            }
            state.reset_connection_state();
            if was_connected {
                state
                    .events
                    .push(ClientEvent::ConnectionChanged { connected: false });
            }
        }
        self.dispatch();
    }

    /// Replaces the bearer token for the active connection without reconnecting.
    pub fn rotate_bearer(&self, bearer: SecretString) -> Result<(), SessionError> {
        let mut state = lock(&self.state);
        let connection = state
            .connection
            .as_mut()
            .filter(|connection| connection.is_connected())
            .ok_or(SessionError::NotConnected)?;
        connection.rotate_bearer(bearer)?;
        state.bearer_revision = state.bearer_revision.wrapping_add(1);
        state.info_read = std::sync::Weak::new();
        Ok(())
    }

    /// Whether the core is connected.
    pub fn is_connected(&self) -> bool {
        lock(&self.state).is_connected()
    }

    /// Last confirmed server info while connected.
    pub fn connected_server(&self) -> Option<ConnectedServer> {
        lock(&self.state).connected.clone()
    }

    /// Filesystem attachment policy from the last `/v1/info` read.
    pub fn attachment_policy(&self) -> FilesystemAttachments {
        lock(&self.state).attachment_policy.clone()
    }

    pub(crate) fn record_attachment_policy(&self, info: &serde_json::Value) {
        lock(&self.state).attachment_policy = FilesystemAttachments::from_info(info);
    }

    /// Cached summary for `session_id`.
    pub fn cached_summary(&self, session_id: &str) -> Option<SessionSummary> {
        lock(&self.state).summaries.get(session_id).cloned()
    }

    /// Shown summaries for `ids` in order, with pending edits applied.
    pub fn shown_summaries(&self, ids: &[String]) -> Vec<SessionSummary> {
        let state = lock(&self.state);
        let rows = ids
            .iter()
            .filter_map(|id| state.summaries.get(id).cloned())
            .collect();
        state.shown_rows(rows)
    }

    /// All cached summaries.
    pub fn cached_summaries(&self) -> Vec<SessionSummary> {
        lock(&self.state).summaries.values().cloned().collect()
    }

    /// Marks whether `session_id` has an open, hydrated live stream.
    pub fn set_live_session(&self, session_id: &str, live: bool) {
        let mut state = lock(&self.state);
        if live {
            state.live_sessions.insert(session_id.to_owned());
        } else {
            state.live_sessions.remove(session_id);
        }
    }

    /// Clears all live session markers.
    pub fn clear_live_sessions(&self) {
        lock(&self.state).live_sessions.clear();
    }

    /// Whether `session_id` has an open, hydrated live stream.
    pub fn is_live_session(&self, session_id: &str) -> bool {
        lock(&self.state).live_sessions.contains(session_id)
    }
}

#[cfg(test)]
pub(crate) mod test_support;

macro_rules! test_mods {
    ($($m:ident),+ $(,)?) => { $(#[cfg(test)] mod $m;)+ };
}
test_mods! {
    discovery_tests, helpers_tests, client_tests, create_tests, configure_tests, fork_tests,
    routing_tests, skills_tests, queue_tests, external_send_tests, export_tests,
    attachment_previews_tests, recovery_tests, sandbox_operations_tests, agent_info_tests,
    pull_requests_tests, workspace_comparison_tests, workspace_pull_requests_tests,
    pull_request_detail_tests, mcp_tools_tests, journal_tests
}
