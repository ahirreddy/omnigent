//! History-vs-live reconciliation.
//!
//! The session stream is a live tail with no replay (wire contract §5), so every (re)connect is
//! "subscribe, then read history, then replay what was buffered meanwhile". This module holds the
//! pure pieces of that handoff, ported from `NativeLab`'s `LocalServerStreaming`
//! (`finishHydration`, `rehydrateAfterMutation`, `recordConfigurationSummary`) and
//! `ConversationState`:
//!
//! - [`header_from_snapshot`], [`header_from_list_item`] and [`history_snapshot`] project REST
//!   reads into reducer state. List rows are sparse: absent fields keep what is known, explicit
//!   nulls clear (divergence D10).
//! - [`MetadataLedger`] stamps every metadata observation so a slow read can never roll back
//!   newer metadata, and a configuration read that crossed a change is rejected.
//! - [`ConversationSync`] owns the live reducer of the watched conversation: it buffers events
//!   while history loads, merges the history into the live state (dedupe by item id, previews
//!   kept in their slot, consumed inputs not repeated) and starts a fresh reducer on every real
//!   reconnect so an in-flight replay cannot double a prefix.
//! - [`ConversationState`] accepts only newer revisions of the same session.

use std::collections::BTreeMap;

use omnigent_protocol::events::SessionTodosEvent;
use omnigent_protocol::sessions::{DEFAULT_FAILURE_MESSAGE, McpStartupStatus};
use omnigent_protocol::{
    ConversationItem, Field, ServerStreamEvent, SessionListItem, SessionSnapshot, SessionStatus,
};
use serde_json::Value;

mod answered_cards;
mod older;

pub use older::{HistoryItems, HistoryPaging, OlderHistoryRequest};

use crate::reducer::{
    ChangeSet, ConversationSnapshot, Decision, Effects, LiveReducer, ProjectionError, ReducerError,
    ReportedValue, Row, SessionEventState, SessionHeader, SessionSettings, TurnStatus,
    WorkspaceFileAccess, decode_event, diff_rows, drop_handback_results, interrupted_reply,
    project_item, sections,
};
use crate::sandbox_state::SandboxProfileName;

/// Browser action ids remembered for de-duplication across replays and reconnects.
pub const MAX_REMEMBERED_BROWSER_ACTIONS: usize = 512;
/// Events buffered at most while a history read is in flight.
pub const MAX_BUFFERED_EVENTS: usize = 1_024;
/// How long a sent message shows its session working without the server reporting the turn.
pub const TURN_EXPECTATION_MS: u64 = 30_000;
/// Title of a session that has none.
pub const UNTITLED_SESSION: &str = "Untitled session";
/// Title of a conversation whose metadata has not loaded yet.
pub const PLACEHOLDER_TITLE: &str = "Conversation";

const WRAPPER_LABEL: &str = "omnigent.wrapper";
const COLLABORATION_LABEL: &str = "omnigent.codex_native.collaboration_mode";
/// Setting events a stable configuration read supersedes.
const SETTING_EVENTS: &[&str] = &[
    "session.goal.updated",
    "session.model",
    "session.reasoning_effort",
    "session.native_reasoning_effort",
    "session.model_options",
    "session.agent_changed",
];
/// Events that may change a session's configuration or status.
const METADATA_EVENTS: &[&str] = &[
    "session.goal.updated",
    "session.model",
    "session.reasoning_effort",
    "session.native_reasoning_effort",
    "session.model_options",
    "session.agent_changed",
    "session.status",
    "response.created",
    "response.in_progress",
    "response.queued",
    "response.elicitation_request",
    "response.elicitation_resolved",
    "response.completed",
    "response.failed",
    "response.incomplete",
    "response.cancelled",
    "session.interrupted",
];

/// Whether `event` reports on the session's turn: a metadata event that is not a setting.
fn reports_turn(event: &ServerStreamEvent) -> bool {
    let kind = event.event_type();
    METADATA_EVENTS.contains(&kind) && !SETTING_EVENTS.contains(&kind)
}

/// Accepts snapshots of one session in increasing revision order.
#[derive(Debug, Clone, PartialEq)]
pub struct ConversationState {
    snapshot: ConversationSnapshot,
}

impl ConversationState {
    /// Starts from `snapshot`.
    #[must_use]
    pub const fn new(snapshot: ConversationSnapshot) -> Self {
        Self { snapshot }
    }

    /// The accepted snapshot.
    #[must_use]
    pub const fn snapshot(&self) -> &ConversationSnapshot {
        &self.snapshot
    }

    /// Replaces the snapshot when `incoming` is the same session with a higher revision. Older and
    /// equal revisions are rejected, so a resolved decision cannot come back.
    pub fn apply(&mut self, incoming: ConversationSnapshot) -> bool {
        if incoming.id() != self.snapshot.id() || incoming.revision <= self.snapshot.revision {
            return false;
        }
        self.snapshot = incoming;
        true
    }
}

/// The sparse settings fields one read reported. Absent keeps, `null` clears.
#[derive(Debug, Clone, Default)]
struct SettingsPatch {
    agent_id: Field<String>,
    harness: Field<String>,
    labels: Field<BTreeMap<String, String>>,
    model_override: Field<String>,
    base_model: Field<String>,
    reported_model: Field<String>,
    reported_reasoning_effort: Field<omnigent_protocol::sessions::NativeReasoningEffort>,
    reasoning_effort: Field<String>,
    model_options: Field<Vec<omnigent_protocol::sessions::NativeModelOption>>,
    host_id: Field<String>,
    host_online: Field<bool>,
    runner_online: Field<bool>,
    runner_id: Field<String>,
    host_resumable: Field<bool>,
    parent_id: Field<String>,
    routing_mode: Field<String>,
    side_chat_allowed: Field<bool>,
    sandbox_profile: Field<Value>,
}

fn same_as<T: PartialEq>(field: &Field<T>, known: Option<&T>) -> bool {
    match field {
        Field::Absent => true,
        Field::Null => known.is_none(),
        Field::Present(value) => known == Some(value),
    }
}

fn reported(field: &Field<String>, target: &mut ReportedValue) {
    match field {
        Field::Absent => {}
        Field::Null => *target = ReportedValue::HarnessDefault,
        Field::Present(value) => {
            *target = ReportedValue::Value {
                value: value.clone(),
            };
        }
    }
}

impl SettingsPatch {
    /// Merges onto `prior`. A different agent or harness starts from scratch, except the
    /// execution metadata, which belongs to the session.
    fn merge(self, prior: Option<&SessionSettings>) -> SessionSettings {
        let same_agent = same_as(&self.agent_id, prior.and_then(|p| p.agent_id.as_ref()))
            && same_as(&self.harness, prior.and_then(|p| p.harness.as_ref()));
        let mut settings = if same_agent {
            prior.cloned().unwrap_or_default()
        } else {
            SessionSettings::default()
        };
        if let Some(prior) = prior {
            settings.host_id.clone_from(&prior.host_id);
            settings.host_online = prior.host_online;
            settings.runner_online = prior.runner_online;
            settings.runner_bound = prior.runner_bound;
            settings.host_resumable = prior.host_resumable;
            settings.side_chat_allowed = prior.side_chat_allowed;
            settings.sandbox_profile.clone_from(&prior.sandbox_profile);
        }
        self.agent_id.apply_to(&mut settings.agent_id);
        self.harness.apply_to(&mut settings.harness);
        if self.labels.is_reported() {
            let labels = self.labels.value();
            settings.wrapper = labels.and_then(|labels| labels.get(WRAPPER_LABEL).cloned());
            settings.side_chat_source_id = labels
                .and_then(crate::session_tools::side_chat_source_id)
                .map(str::to_owned);
            let label = |key: &str| {
                labels
                    .and_then(|labels| labels.get(key))
                    .map(String::as_str)
            };
            settings.is_side_chat = crate::session_tools::is_side_chat(label);
            settings.closed = crate::session_tools::is_closed(label);
        }
        reported(&self.model_override, &mut settings.model_override);
        if crate::config::session::uses_harness_model_report(
            settings.harness.as_deref(),
            settings.wrapper.as_deref(),
        ) {
            if self.reported_model.is_reported() {
                settings.observe_model(&self.reported_model);
            } else if !settings.has_model_report {
                self.base_model.apply_to(&mut settings.base_model);
            }
        } else {
            self.base_model.apply_to(&mut settings.base_model);
        }
        if let Some(report) = ReportedValue::observation(&self.reported_reasoning_effort) {
            settings.reported_reasoning_effort = Some(report);
        }
        reported(&self.reasoning_effort, &mut settings.reasoning_effort);
        if self.model_options.is_reported() {
            settings.model_options = self.model_options.into_value().unwrap_or_default();
        }
        if self.host_id.is_reported() {
            let host = self.host_id.value().cloned();
            if settings.host_id != host {
                settings.host_online = None;
                settings.runner_online = None;
                settings.runner_bound = None;
                settings.host_resumable = None;
            }
            settings.host_id = host;
        }
        self.host_online.apply_to(&mut settings.host_online);
        self.runner_online.apply_to(&mut settings.runner_online);
        if self.runner_id.is_reported() {
            settings.runner_bound = Some(self.runner_id.value().is_some_and(|id| !id.is_empty()));
        }
        self.host_resumable.apply_to(&mut settings.host_resumable);
        self.parent_id.apply_to(&mut settings.parent_id);
        self.routing_mode.apply_to(&mut settings.routing_mode);
        // `null` means the response did not compute it, so the last answer stands.
        if let Some(allowed) = self.side_chat_allowed.value() {
            settings.side_chat_allowed = Some(*allowed);
        }
        if self.sandbox_profile.is_reported() {
            settings.sandbox_profile = self
                .sandbox_profile
                .value()
                .and_then(SandboxProfileName::of);
        }
        settings
    }
}

/// The header fields common to list rows and snapshots.
struct HeaderPatch<'a> {
    goal_observation: Option<&'a omnigent_protocol::goal::SessionGoalObservation>,
    id: &'a str,
    status: &'a SessionStatus,
    pending: bool,
    title: &'a Field<String>,
    permission_level: &'a Field<i64>,
    shared_files: Option<bool>,
    archived: &'a Field<bool>,
    failure_message: Option<String>,
    settings: SettingsPatch,
}

impl HeaderPatch<'_> {
    fn merge(self, previous: Option<&SessionHeader>) -> Result<SessionHeader, ProjectionError> {
        let status = match self.status {
            _ if self.pending => TurnStatus::NeedsResponse,
            SessionStatus::Idle | SessionStatus::Failed => TurnStatus::Idle,
            SessionStatus::Running | SessionStatus::Waiting | SessionStatus::Launching => {
                TurnStatus::Running
            }
            SessionStatus::Unknown { value } => {
                return Err(ProjectionError::UnknownStatus {
                    session_id: self.id.to_owned(),
                    status: value.clone(),
                });
            }
        };
        let title = match self.title {
            Field::Present(title) if !title.is_empty() => title.clone(),
            Field::Present(_) | Field::Null => UNTITLED_SESSION.to_owned(),
            Field::Absent => {
                previous.map_or_else(|| UNTITLED_SESSION.to_owned(), |p| p.title.clone())
            }
        };
        let permission_level = match self.permission_level {
            Field::Present(level) => Some(*level),
            Field::Null => None,
            Field::Absent => previous.and_then(|p| p.permission_level),
        };
        let read_only = match self.permission_level {
            Field::Present(level) => *level < 2,
            Field::Null => true,
            Field::Absent => previous.is_none_or(|p| p.read_only),
        };
        let workspace_file_access = self
            .shared_files
            .map(|shared| WorkspaceFileAccess {
                editor: permission_level.is_none_or(|level| level >= 2),
                shared,
            })
            .or_else(|| {
                previous
                    .and_then(|p| p.workspace_file_access)
                    .map(|mut access| {
                        if let Field::Present(level) = self.permission_level {
                            access.editor = *level >= 2;
                        }
                        access
                    })
            });
        let archived = match self.archived {
            Field::Present(archived) => *archived,
            Field::Null => false,
            Field::Absent => previous.is_some_and(|p| p.archived),
        };
        let prior_settings = previous.and_then(|p| p.settings.as_ref());
        let settings = self.settings.merge(prior_settings);
        Ok(SessionHeader {
            goal_observation: crate::config::session::newest_scoped_goal(
                settings.harness.as_deref(),
                settings.wrapper.as_deref(),
                previous.and_then(|header| header.goal_observation.as_ref()),
                self.goal_observation,
            )
            .cloned(),
            id: self.id.to_owned(),
            title,
            status,
            read_only,
            archived,
            permission_level,
            workspace_file_access,
            failure_message: self.failure_message,
            settings: Some(settings),
            sandbox_launch: None,
            metadata_revision: previous.and_then(|p| p.metadata_revision),
        })
    }
}

/// The header of a full session read, merged onto what is known.
///
/// # Errors
///
/// The session status is one this client does not know.
pub fn header_from_snapshot(
    session: &SessionSnapshot,
    previous: Option<&SessionHeader>,
) -> Result<SessionHeader, ProjectionError> {
    let previous = previous.filter(|header| header.id == session.id);
    HeaderPatch {
        goal_observation: session.native_goal.as_ref(),
        id: &session.id,
        status: &session.status,
        pending: !session.pending_elicitations.is_empty(),
        title: &session.title,
        permission_level: &session.permission_level,
        shared_files: Some(
            session
                .share_workspace_files
                .value()
                .copied()
                .unwrap_or(false),
        ),
        archived: &session.archived,
        failure_message: session.failure_message().map(str::to_owned),
        settings: SettingsPatch {
            agent_id: session.agent_id.clone(),
            harness: session.harness.clone(),
            labels: session.labels.clone(),
            model_override: session.model_override.clone(),
            base_model: session.llm_model.clone(),
            reported_model: session.reported_model.clone(),
            reported_reasoning_effort: session.reported_reasoning_effort.clone(),
            reasoning_effort: session.reasoning_effort.clone(),
            model_options: session.model_options.clone(),
            host_id: session.host_id.clone(),
            host_online: session.host_online.clone(),
            runner_online: session.runner_online.clone(),
            runner_id: session.runner_id.clone(),
            host_resumable: session.host_resumable.clone(),
            parent_id: session.parent_session_id.clone(),
            routing_mode: session.cost_control_mode_override.clone(),
            side_chat_allowed: session.side_chat_allowed.clone(),
            sandbox_profile: session.sandbox_profile.clone(),
        },
    }
    .merge(previous)
}

/// The header of a session list row (REST page or WebSocket frame), merged onto what is known.
///
/// List rows never carry snapshot-only fields (model override, base model, model options,
/// resumability, routing), so those always keep their known values.
///
/// # Errors
///
/// The session status is one this client does not know.
pub fn header_from_list_item(
    row: &SessionListItem,
    previous: Option<&SessionHeader>,
) -> Result<SessionHeader, ProjectionError> {
    let previous = previous.filter(|header| header.id == row.id);
    let failure_message = (row.status == SessionStatus::Failed).then(|| {
        previous
            .and_then(|p| p.failure_message.clone())
            .unwrap_or_else(|| DEFAULT_FAILURE_MESSAGE.to_owned())
    });
    HeaderPatch {
        goal_observation: row.native_goal.as_ref(),
        id: &row.id,
        status: &row.status,
        pending: row
            .pending_elicitations_count
            .value()
            .is_some_and(|count| *count > 0),
        title: &row.title,
        permission_level: &row.permission_level,
        shared_files: None,
        archived: &row.archived,
        failure_message,
        settings: SettingsPatch {
            agent_id: row.agent_id.clone(),
            harness: row.harness.clone(),
            labels: row.labels.clone(),
            reported_reasoning_effort: row.reported_reasoning_effort.clone(),
            reasoning_effort: row.reasoning_effort.clone(),
            host_id: row.host_id.clone(),
            host_online: row.host_online.clone(),
            runner_online: row.runner_online.clone(),
            runner_id: row.runner_id.clone(),
            parent_id: row.parent_session_id.clone(),
            ..SettingsPatch::default()
        },
    }
    .merge(previous)
}

/// The sparse session metadata a snapshot reports.
#[must_use]
pub fn event_state_from_snapshot(session: &SessionSnapshot) -> SessionEventState {
    let todos = session.todos.value().map(|todos| {
        SessionTodosEvent {
            conversation_id: None,
            todos: todos.clone(),
        }
        .valid_todos()
    });
    let mcp_startup = session.mcp_startup.value().map(|servers| {
        let mut servers = servers.clone();
        servers.retain(|_, server| !matches!(server.status, McpStartupStatus::Unknown { .. }));
        servers
    });
    let collaboration_mode = session
        .labels
        .value()
        .and_then(|labels| labels.get(COLLABORATION_LABEL).cloned());
    SessionEventState {
        status: Some(session.status.as_str().to_owned()),
        background_task_count: session.background_task_count.value().copied(),
        background_tasks: session.background_task_count.value().is_some().then(|| {
            session
                .background_tasks
                .value()
                .cloned()
                .unwrap_or_default()
        }),
        context_tokens: session.last_total_tokens.value().copied(),
        context_window: session
            .context_window
            .value()
            .copied()
            .filter(|window| *window > 0),
        total_cost_usd: session
            .total_cost_usd
            .value()
            .copied()
            .filter(|cost| cost.is_finite() && *cost >= 0.0),
        usage_by_model: session.usage_by_model.value().cloned(),
        cost_hidden: session.cost_hidden.value().copied(),
        todos,
        mcp_startup,
        terminal_pending: session.terminal_pending.value().copied(),
        sandbox: session.sandbox_status.value().cloned(),
        sandbox_settled: matches!(session.sandbox_status, Field::Null).then_some(true),
        collaboration_mode,
        ..SessionEventState::default()
    }
}

/// Rows for history items in chronological order, de-duplicated by item id.
///
/// A repeated id keeps its first position and its latest content. Hidden context is skipped; an
/// interrupt marker among it marks the reply it cut off as interrupted (see
/// [`interrupted_reply`]). A sub-agent handback shown as its answer drops its delivery result.
///
/// # Errors
///
/// An item cannot be shown (see [`project_item`]).
pub fn history_rows(items: &[ConversationItem]) -> Result<Vec<Row>, ProjectionError> {
    project_history_rows(items.iter(), &answered_cards::tool_outputs(items.iter()))
}

fn project_history_rows<'a>(
    items: impl Iterator<Item = &'a ConversationItem>,
    outputs: &BTreeMap<&str, &omnigent_protocol::items::ToolOutput>,
) -> Result<Vec<Row>, ProjectionError> {
    let mut cards = BTreeMap::new();
    let mut rows: Vec<Row> = Vec::with_capacity(items.size_hint().0);
    let mut positions: BTreeMap<String, usize> = BTreeMap::new();
    for item in items {
        let Some(row) = project_item(item)? else {
            if item.is_interrupt_marker()
                && let Some(reply) = interrupted_reply(&rows).and_then(|at| rows.get_mut(at))
            {
                reply.interrupted = true;
            }
            continue;
        };
        if let Some(card) = answered_cards::answered_card(item, outputs) {
            cards.insert(item.id.as_str(), card);
        } else {
            cards.remove(item.id.as_str());
        }
        if let Some(slot) = positions.get(&row.id).and_then(|at| rows.get_mut(*at)) {
            *slot = row;
        } else {
            positions.insert(row.id.clone(), rows.len());
            rows.push(row);
        }
    }
    drop_handback_results(&mut rows);
    if !cards.is_empty() {
        rows = rows
            .into_iter()
            .flat_map(|row| {
                cards
                    .remove(row.id.as_str())
                    .into_iter()
                    .chain(std::iter::once(row))
            })
            .collect();
    }
    Ok(rows)
}

/// The authoritative conversation for a session read plus its history (chronological).
///
/// # Errors
///
/// An item cannot be shown (see [`project_item`]).
pub fn history_snapshot(
    session: &SessionSnapshot,
    items: &[ConversationItem],
    header: SessionHeader,
) -> Result<ConversationSnapshot, ProjectionError> {
    let decisions = session
        .pending_elicitations
        .iter()
        .map(|request| Decision::pending(request.clone(), &session.id))
        .collect();
    let mut rows = history_rows(items)?;
    LiveReducer::place_failed_inputs(&mut rows, &session.failed_inputs, items.iter());
    Ok(ConversationSnapshot {
        revision: 0,
        header,
        rows,
        decisions,
        event_state: event_state_from_snapshot(session),
    })
}

/// Per-session metadata epochs and the latest known headers.
///
/// Every observation that may change a session's configuration or status bumps its epoch. A read
/// that started at an older epoch must not replace newer metadata: it keeps the cached header (or,
/// for a configuration read, is rejected as changed elsewhere).
#[derive(Debug, Clone, Default)]
pub struct MetadataLedger {
    epochs: BTreeMap<String, u64>,
    headers: BTreeMap<String, SessionHeader>,
    revision: u64,
}

fn scoped_model<'a>(event: &'a ServerStreamEvent, session_id: &str) -> Option<&'a Field<String>> {
    match event {
        ServerStreamEvent::SessionModel(report)
            if report
                .conversation_id
                .as_deref()
                .is_none_or(|scope| scope == session_id)
                && report.model.is_reported() =>
        {
            Some(&report.model)
        }
        _ => None,
    }
}

fn scoped_effort(event: &ServerStreamEvent, session_id: &str) -> Option<ReportedValue> {
    match event {
        ServerStreamEvent::SessionNativeReasoningEffort(report)
            if report
                .conversation_id
                .as_deref()
                .is_none_or(|scope| scope == session_id) =>
        {
            ReportedValue::observation(&report.reported_reasoning_effort)
        }
        _ => None,
    }
}

impl MetadataLedger {
    /// The session's current epoch.
    #[must_use]
    pub fn epoch(&self, session_id: &str) -> u64 {
        self.epochs.get(session_id).copied().unwrap_or_default()
    }

    /// Every session's epoch.
    #[must_use]
    pub fn epochs(&self) -> BTreeMap<String, u64> {
        self.epochs.clone()
    }

    /// The latest known header.
    #[must_use]
    pub fn header(&self, session_id: &str) -> Option<&SessionHeader> {
        self.headers.get(session_id)
    }

    fn bump(&mut self, session_id: &str) {
        let epoch = self.epochs.entry(session_id.to_owned()).or_default();
        *epoch = epoch.wrapping_add(1);
    }

    /// Notes a stream event on `session_id`'s stream.
    pub fn record_event(&mut self, session_id: &str, event: &ServerStreamEvent) {
        if let ServerStreamEvent::SessionGoalUpdated(report) = event {
            if report.conversation_id != session_id {
                return;
            }
            if let Some(header) = self.headers.get_mut(session_id) {
                header.merge_goal(Some(&report.observation));
            }
        }
        if matches!(event, ServerStreamEvent::SessionModel(_)) {
            let Some(model) = scoped_model(event, session_id) else {
                return;
            };
            if let Some(settings) = self
                .headers
                .get_mut(session_id)
                .and_then(|h| h.settings.as_mut())
            {
                settings.observe_model(model);
            }
        }
        if let Some(effort) = scoped_effort(event, session_id)
            && let Some(settings) = self
                .headers
                .get_mut(session_id)
                .and_then(|h| h.settings.as_mut())
        {
            settings.reported_reasoning_effort = Some(effort);
        }
        if METADATA_EVENTS.contains(&event.event_type()) {
            self.bump(session_id);
        }
    }

    /// Stamps a freshly read header with the next metadata revision. A configuration, status,
    /// permission or archive change (or a first observation) bumps the session's epoch.
    pub fn record(&mut self, mut header: SessionHeader) -> SessionHeader {
        let changed = self.headers.get(&header.id).is_none_or(|known| {
            known.settings != header.settings
                || known.status != header.status
                || known.read_only != header.read_only
                || known.workspace_file_access != header.workspace_file_access
                || known.archived != header.archived
        });
        if changed {
            self.bump(&header.id);
        }
        self.revision = self.revision.wrapping_add(1);
        header.metadata_revision = Some(self.revision);
        header
    }

    /// Caches `header` as the latest known.
    pub fn cache(&mut self, header: SessionHeader) {
        self.headers.insert(header.id.clone(), header);
    }

    /// Forgets sessions the caller lost access to.
    pub fn remove(&mut self, session_ids: &[String]) {
        for id in session_ids {
            self.bump(id);
            self.headers.remove(id);
        }
    }

    /// The cached header when the session changed since `epoch` (a read that started then must
    /// not roll it back).
    #[must_use]
    pub fn newer_than(&self, session_id: &str, epoch: u64) -> Option<&SessionHeader> {
        (self.epoch(session_id) != epoch)
            .then(|| self.header(session_id))
            .flatten()
    }
}

/// A history read the host must perform: `GET /v1/sessions/{id}?include_items=false` plus the
/// newest `/items` pages, then [`ConversationSync::finish_hydration`] with this request.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HydrationRequest {
    /// The session.
    pub session_id: String,
    generation: u64,
    ticket: u64,
    epoch: u64,
}

/// A configuration read in flight (see [`ConversationSync::begin_configuration_read`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConfigurationRead {
    /// The session.
    pub session_id: String,
    generation: u64,
    epoch: u64,
}

/// A session list read in flight (see [`ConversationSync::begin_list_read`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ListRead {
    epochs: BTreeMap<String, u64>,
}

/// Why the conversation sync could not apply an input.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum SyncError {
    /// An event could not be decoded or applied.
    #[error(transparent)]
    Reducer(#[from] ReducerError),
    /// A history read could not be shown.
    #[error(transparent)]
    Projection(#[from] ProjectionError),
    /// More events arrived during one history read than can be buffered; reconnect.
    #[error("more than {limit} events arrived while history was loading")]
    BufferOverflow {
        /// The buffer limit.
        limit: usize,
    },
}

/// Why a configuration read was not accepted.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ConfigurationReadError {
    /// The configuration changed while the read was in flight; review the current settings.
    #[error("settings changed elsewhere while they were being read")]
    ChangedElsewhere,
    /// The stream was stopped or restarted while the read was in flight.
    #[error("the conversation stream changed while settings were being read")]
    StreamChanged,
    /// The server answered for a different session.
    #[error("asked for session `{expected}` but the server answered for `{received}`")]
    WrongSession {
        /// The requested session.
        expected: String,
        /// The answered session.
        received: String,
    },
    /// The read could not be shown.
    #[error(transparent)]
    Projection(#[from] ProjectionError),
}

/// What a sync input changed and asks for.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SyncUpdate {
    /// UI changes to the watched conversation.
    pub changes: ChangeSet,
    /// Host effects of the applied event.
    pub effects: Effects,
    /// A history read to start.
    pub hydrate: Option<HydrationRequest>,
    /// Headers learned from a list read or frame, in row order.
    pub headers: Vec<SessionHeader>,
    /// The conversation's revision after this update.
    pub revision: u64,
}

/// Whether the conversation is watched and its stream attached.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Link {
    /// Watching stopped; every input is dropped.
    Stopped,
    /// Watched, no stream attached.
    Watching,
    /// Watched with a stream attached.
    Streaming,
}

/// The history read state.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Hydration {
    /// No read in flight.
    Idle,
    /// A read is in flight; `again` asks for another once it lands.
    InFlight { ticket: u64, again: bool },
}

/// The live state of the watched conversation and the hydration handoff around it.
#[derive(Debug, Clone)]
pub struct ConversationSync {
    session_id: String,
    generation: u64,
    link: Link,
    reducer: Option<LiveReducer>,
    displaced: Option<ConversationSnapshot>,
    hydration: Hydration,
    next_ticket: u64,
    baseline: Option<LiveReducer>,
    buffered: Vec<ServerStreamEvent>,
    ledger: MetadataLedger,
    revision: u64,
    /// Browser actions already handed to the host, oldest first; survives reconnects.
    browser_actions: std::collections::VecDeque<String>,
    /// History loaded above the newest page; survives rehydrations and reconnects.
    older: older::OlderHistory,
    /// A message this client sent whose turn the server has not reported yet: the idle session
    /// shows working meanwhile (see [`Self::expect_turn`]).
    expected_turn: Option<u64>,
}

impl ConversationSync {
    /// Starts watching `session_id` (no stream yet).
    #[must_use]
    pub fn new(session_id: impl Into<String>) -> Self {
        Self {
            session_id: session_id.into(),
            generation: 0,
            link: Link::Watching,
            reducer: None,
            displaced: None,
            hydration: Hydration::Idle,
            next_ticket: 0,
            baseline: None,
            buffered: Vec::new(),
            ledger: MetadataLedger::default(),
            revision: 0,
            browser_actions: std::collections::VecDeque::new(),
            older: older::OlderHistory::default(),
            expected_turn: None,
        }
    }

    /// The watched session.
    #[must_use]
    pub fn session_id(&self) -> &str {
        &self.session_id
    }

    /// The live reducer, once there is one.
    #[must_use]
    pub const fn reducer(&self) -> Option<&LiveReducer> {
        self.reducer.as_ref()
    }

    /// The conversation as last published: the live state, or the state shown before a reconnect.
    #[must_use]
    pub fn published(&self) -> Option<&ConversationSnapshot> {
        self.reducer
            .as_ref()
            .map(LiveReducer::snapshot)
            .or(self.displaced.as_ref())
    }

    /// The metadata ledger.
    #[must_use]
    pub const fn ledger(&self) -> &MetadataLedger {
        &self.ledger
    }

    /// A history read is in flight.
    #[must_use]
    pub const fn is_hydrating(&self) -> bool {
        matches!(self.hydration, Hydration::InFlight { .. })
    }

    /// Another history read was requested while one was in flight.
    #[must_use]
    pub const fn hydration_requested_again(&self) -> bool {
        matches!(self.hydration, Hydration::InFlight { again: true, .. })
    }

    /// The types of the events buffered for the in-flight history read.
    #[must_use]
    pub fn buffered_event_types(&self) -> Vec<&str> {
        self.buffered
            .iter()
            .map(ServerStreamEvent::event_type)
            .collect()
    }

    fn publish(&mut self, mut changes: ChangeSet) -> SyncUpdate {
        if let Some(header) = changes.header.as_mut() {
            self.show_expected_turn(header);
        }
        if !changes.is_empty() {
            self.revision += 1;
        }
        SyncUpdate {
            changes,
            revision: self.revision,
            ..SyncUpdate::default()
        }
    }

    /// The header as shown: the published one, working while a sent message's turn is expected.
    #[must_use]
    pub fn shown_header(&self) -> Option<SessionHeader> {
        let mut header = self.published()?.header.clone();
        self.show_expected_turn(&mut header);
        Some(header)
    }

    fn show_expected_turn(&self, header: &mut SessionHeader) {
        if self.expected_turn.is_some() && header.status == TurnStatus::Idle {
            header.status = TurnStatus::Running;
        }
    }

    /// The live header's status as shown.
    fn shown_status(&self) -> Option<TurnStatus> {
        let mut header = self.reducer.as_ref()?.snapshot().header.clone();
        self.show_expected_turn(&mut header);
        Some(header.status)
    }

    /// A message was sent: the idle conversation shows working until the server reports the
    /// turn, [`Self::end_turn_expectation`] takes it back or [`TURN_EXPECTATION_MS`] passes. A
    /// conversation that is not idle, or not loaded, changes nothing.
    pub fn expect_turn(&mut self, expectation: u64) -> SyncUpdate {
        let idle = self
            .reducer
            .as_ref()
            .is_some_and(|reducer| reducer.snapshot().header.status == TurnStatus::Idle);
        if self.link == Link::Stopped || !idle {
            return SyncUpdate::default();
        }
        self.expected_turn = Some(expectation);
        self.publish_shown_status(Some(TurnStatus::Idle))
    }

    /// The send behind `expectation` was refused, or its time ran out: the conversation shows
    /// what the server last reported. Another expectation stays.
    pub fn end_turn_expectation(&mut self, expectation: u64) -> SyncUpdate {
        if self.expected_turn != Some(expectation) {
            return SyncUpdate::default();
        }
        let shown = self.shown_status();
        self.expected_turn = None;
        self.publish_shown_status(shown)
    }

    /// Whether `event` is the server's word on the turn a sent message expects: a status, or a
    /// response that ended. A native harness's turn outlives the response that typed its prompt,
    /// so that response's completion is not.
    fn reports_turn_outcome(&self, event: &ServerStreamEvent) -> bool {
        match event.event_type() {
            "session.status"
            | "session.interrupted"
            | "response.failed"
            | "response.incomplete"
            | "response.cancelled" => true,
            "response.completed" => !self
                .reducer
                .as_ref()
                .is_some_and(LiveReducer::is_native_session),
            _ => false,
        }
    }

    /// Publishes the live header when its shown status is no longer `before`.
    fn publish_shown_status(&mut self, before: Option<TurnStatus>) -> SyncUpdate {
        let changes = match &self.reducer {
            Some(reducer) if self.shown_status() != before => ChangeSet {
                header: Some(reducer.snapshot().header.clone()),
                ..ChangeSet::default()
            },
            _ => ChangeSet::default(),
        };
        self.publish(changes)
    }

    /// Installs a conversation loaded before the stream (for example a cached first page).
    pub fn adopt(&mut self, snapshot: ConversationSnapshot) -> SyncUpdate {
        let changes = self.replace_reducer(LiveReducer::new(snapshot));
        self.publish(changes)
    }

    /// Replaces the reducer, reporting the changes against what was published.
    fn replace_reducer(&mut self, next: LiveReducer) -> ChangeSet {
        let changes = self.changes_to(&next);
        self.reducer = Some(next);
        self.displaced = None;
        changes
    }

    /// What showing `next` changes from what is published.
    fn changes_to(&self, next: &LiveReducer) -> ChangeSet {
        let next_snapshot = next.snapshot();
        let mut changes = ChangeSet {
            rows: diff_rows(&[], &next_snapshot.rows),
            header: Some(next_snapshot.header.clone()),
            decisions: Some(next_snapshot.decisions.clone()),
            sections: Some(next.sections().to_vec()),
        };
        if let Some(old) = self.published() {
            changes.rows = diff_rows(&old.rows, &next_snapshot.rows);
            changes.header =
                (old.header != next_snapshot.header).then(|| next_snapshot.header.clone());
            changes.decisions =
                (old.decisions != next_snapshot.decisions).then(|| next_snapshot.decisions.clone());
            changes.sections =
                (sections(&old.event_state) != next.sections()).then(|| next.sections().to_vec());
        }
        changes
    }

    /// A reducer for a live event when none exists: the committed part of what was shown, or an
    /// empty read-only conversation until metadata loads.
    fn fresh_reducer(&self) -> LiveReducer {
        LiveReducer::new(self.displaced.as_ref().map_or_else(
            || {
                ConversationSnapshot::new(
                    self.ledger
                        .header(&self.session_id)
                        .cloned()
                        .unwrap_or_else(|| {
                            let mut header =
                                SessionHeader::new(self.session_id.clone(), PLACEHOLDER_TITLE);
                            header.read_only = true;
                            header
                        }),
                )
            },
            |old| {
                let mut old = old.clone();
                old.rows.retain(|row| !row.is_ephemeral());
                old
            },
        ))
    }

    /// The stream (re)connected: start a fresh reducer and read history. Events that arrive before
    /// the read finishes are shown at once and replayed onto the history when it lands.
    pub fn open_stream(&mut self) -> HydrationRequest {
        self.link = Link::Streaming;
        if let Some(reducer) = self.reducer.take() {
            self.displaced = Some(reducer.into_snapshot());
        }
        self.buffered.clear();
        self.baseline = None;
        self.new_request()
    }

    /// The stream ended or failed; the in-flight history read is abandoned.
    pub fn close_stream(&mut self) {
        if self.link == Link::Streaming {
            self.link = Link::Watching;
        }
        self.hydration = Hydration::Idle;
        self.baseline = None;
        self.buffered.clear();
    }

    /// Stops watching: later events, hydrations and reads for this generation are dropped.
    pub fn stop(&mut self) {
        self.close_stream();
        self.link = Link::Stopped;
        self.generation += 1;
        self.reducer = None;
        self.displaced = None;
        self.expected_turn = None;
        self.older.clear();
    }

    fn new_request(&mut self) -> HydrationRequest {
        self.next_ticket += 1;
        self.hydration = Hydration::InFlight {
            ticket: self.next_ticket,
            again: false,
        };
        HydrationRequest {
            session_id: self.session_id.clone(),
            generation: self.generation,
            ticket: self.next_ticket,
            epoch: self.ledger.epoch(&self.session_id),
        }
    }

    /// Asks for a history read (after a mutation, a reconcile effect or a sparse list change).
    /// While one is in flight another is queued instead, and `None` is returned.
    pub fn request_hydration(&mut self) -> Option<HydrationRequest> {
        if self.link == Link::Stopped {
            return None;
        }
        if let Hydration::InFlight { again, .. } = &mut self.hydration {
            *again = true;
            return None;
        }
        self.buffered.clear();
        self.baseline.clone_from(&self.reducer);
        Some(self.new_request())
    }

    fn is_current(&self, request: &HydrationRequest) -> bool {
        self.link != Link::Stopped
            && request.generation == self.generation
            && request.session_id == self.session_id
            && matches!(self.hydration, Hydration::InFlight { ticket, .. } if ticket == request.ticket)
    }

    /// The history read for `request` failed. Returns whether it was the current read; the host
    /// should reconnect the stream (which starts a new read).
    pub fn hydration_failed(&mut self, request: &HydrationRequest) -> bool {
        if !self.is_current(request) {
            return false;
        }
        self.close_stream();
        true
    }

    /// Applies one stream event payload (the SSE `data:` JSON).
    ///
    /// # Errors
    ///
    /// The event does not decode or apply ([`SyncError::Reducer`]), or too many events arrived
    /// during one history read ([`SyncError::BufferOverflow`]). Nothing changes on error.
    pub fn handle_event(&mut self, value: Value) -> Result<SyncUpdate, SyncError> {
        if self.link == Link::Stopped {
            return Ok(SyncUpdate::default());
        }
        let Some(event) = decode_event(value, &self.session_id).map_err(ReducerError::from)? else {
            return Ok(SyncUpdate::default());
        };
        if self.is_hydrating() && self.buffered.len() >= MAX_BUFFERED_EVENTS {
            return Err(SyncError::BufferOverflow {
                limit: MAX_BUFFERED_EVENTS,
            });
        }
        let shown_before = self.shown_status();
        let (mut reducer, mut changes) = if let Some(reducer) = self.reducer.take() {
            (reducer, ChangeSet::default())
        } else {
            let fresh = self.fresh_reducer();
            let changes = self.changes_to(&fresh);
            self.displaced = None;
            (fresh, changes)
        };
        let applied = reducer.apply(&event);
        self.reducer = Some(reducer);
        let mut outcome = applied?;
        self.older.settle_startup(&event);
        self.ledger.record_event(&self.session_id, &event);
        if let Some(request) = &outcome.effects.browser_action {
            if self.browser_actions.contains(&request.action_id) {
                outcome.effects.browser_action = None;
            } else {
                if self.browser_actions.len() >= MAX_REMEMBERED_BROWSER_ACTIONS {
                    self.browser_actions.pop_front();
                }
                self.browser_actions.push_back(request.action_id.clone());
            }
        }
        changes.extend(outcome.changes);
        if self.expected_turn.is_some() && self.reports_turn_outcome(&event) {
            self.expected_turn = None;
            if changes.header.is_none() && self.shown_status() != shown_before {
                changes.header = self.published().map(|snapshot| snapshot.header.clone());
            }
        }
        if self.is_hydrating() {
            self.buffered.push(event);
        }
        let hydrate = if outcome.effects.reconcile {
            self.request_hydration()
        } else {
            None
        };
        let mut update = self.publish(changes);
        update.effects = outcome.effects;
        update.hydrate = hydrate;
        Ok(update)
    }

    /// [`Self::finish_hydration_page`] for a read that holds the whole history.
    ///
    /// # Errors
    ///
    /// As [`Self::finish_hydration_page`].
    pub fn finish_hydration(
        &mut self,
        request: &HydrationRequest,
        session: &SessionSnapshot,
        items: &[ConversationItem],
    ) -> Result<SyncUpdate, SyncError> {
        self.finish_hydration_page(request, session, items, None)
    }

    /// The history read for `request` finished with `session`, its newest `items`
    /// (chronological) and the cursor for older items. Older pages loaded earlier are shown above
    /// the items while the page still reaches them.
    ///
    /// The read is merged into the live state: committed rows replace their previews, previews not
    /// in history yet keep their slot, buffered events are replayed onto the history (so a
    /// consumed input is not repeated), a newer header learned meanwhile is kept, and so is the
    /// turn status the stream reported meanwhile. A stale request (superseded, or from a stopped
    /// stream) changes nothing.
    ///
    /// # Errors
    ///
    /// The read cannot be shown or a buffered event no longer applies. The sync is unchanged;
    /// call [`ConversationSync::hydration_failed`] and reconnect.
    pub fn finish_hydration_page(
        &mut self,
        request: &HydrationRequest,
        session: &SessionSnapshot,
        items: &[ConversationItem],
        older_cursor: Option<&str>,
    ) -> Result<SyncUpdate, SyncError> {
        if !self.is_current(request) || session.id != self.session_id {
            return Ok(SyncUpdate::default());
        }
        let read = header_from_snapshot(session, self.ledger.header(&session.id))?;
        let header = match self.ledger.newer_than(&session.id, request.epoch) {
            // Newer settings stand, but no earlier read knows the turn status better than this one.
            Some(newer) => SessionHeader {
                status: read.status,
                workspace_file_access: newer.workspace_file_access.or_else(|| {
                    read.workspace_file_access.map(|mut access| {
                        if let Some(level) = newer.permission_level {
                            access.editor = level >= 2;
                        }
                        access
                    })
                }),
                ..newer.clone()
            },
            None => read,
        };
        // Composed on a copy so a read that cannot be shown leaves paging as it was.
        let mut older = self.older.clone();
        let items = older.compose_snapshot(session, items, older_cursor);
        let authoritative = history_snapshot(session, &items, header)?;
        let mut current = self.baseline.clone().map_or_else(
            || LiveReducer::new(authoritative.clone()),
            |mut baseline| {
                baseline.reconcile(authoritative.clone());
                baseline
            },
        );
        let mut again = self.hydration_requested_again();
        for event in &self.buffered {
            let effects = current.apply(event)?.effects;
            older.settle_startup(event);
            again |= effects.reconcile;
        }
        // What the stream said about the turn during the read is newer than the read.
        let mut header = authoritative.header;
        header.merge_goal(current.snapshot().header.goal_observation.as_ref());
        if self.buffered.iter().any(reports_turn) {
            header.status = current.snapshot().header.status;
        }
        if let Some(settings) = &mut header.settings {
            for event in &self.buffered {
                if let Some(model) = scoped_model(event, &self.session_id) {
                    settings.observe_model(model);
                }
                if let Some(effort) = scoped_effort(event, &self.session_id) {
                    settings.reported_reasoning_effort = Some(effort);
                }
            }
        }
        let header = self.ledger.record(header);
        self.ledger.cache(header.clone());
        current.set_header(header);
        self.buffered.clear();
        self.baseline = None;
        self.hydration = Hydration::Idle;
        self.older = older;
        let changes = match self.reducer.as_mut() {
            Some(live) => {
                let mut reconciled = current.into_snapshot();
                reconciled.rows.retain(|row| !row.is_ephemeral());
                live.reconcile(reconciled)
            }
            None => self.replace_reducer(current),
        };
        // A read that shows the turn under way settles the expectation of a sent message.
        if self
            .reducer
            .as_ref()
            .is_some_and(|reducer| reducer.snapshot().header.status != TurnStatus::Idle)
        {
            self.expected_turn = None;
        }
        let hydrate = if again {
            self.request_hydration()
        } else {
            None
        };
        let mut update = self.publish(changes);
        update.hydrate = hydrate;
        Ok(update)
    }

    /// Records the result of a changed-files fetch for `environment` of the watched session.
    pub fn set_changed_files(
        &mut self,
        environment: &str,
        files: crate::reducer::ChangedFiles,
    ) -> SyncUpdate {
        let changes = self
            .reducer
            .as_mut()
            .map(|reducer| reducer.set_changed_files(environment, files))
            .unwrap_or_default();
        self.publish(changes)
    }

    /// Starts a configuration read of `session_id` (`GET /v1/sessions/{id}`).
    #[must_use]
    pub fn begin_configuration_read(&self, session_id: &str) -> ConfigurationRead {
        ConfigurationRead {
            session_id: session_id.to_owned(),
            generation: self.generation,
            epoch: self.ledger.epoch(session_id),
        }
    }

    /// Accepts a configuration read unless anything that could change the configuration was
    /// observed while it was in flight. An accepted read supersedes buffered setting events.
    ///
    /// # Errors
    ///
    /// [`ConfigurationReadError::ChangedElsewhere`] when the configuration may have changed during
    /// the read; nothing is cached. Also a wrong session, a restarted stream, or an unknown status.
    pub fn finish_configuration_read(
        &mut self,
        read: &ConfigurationRead,
        session: &SessionSnapshot,
    ) -> Result<(SessionHeader, SyncUpdate), ConfigurationReadError> {
        if session.id != read.session_id {
            return Err(ConfigurationReadError::WrongSession {
                expected: read.session_id.clone(),
                received: session.id.clone(),
            });
        }
        if read.epoch != self.ledger.epoch(&read.session_id) {
            return Err(ConfigurationReadError::ChangedElsewhere);
        }
        if read.generation != self.generation {
            return Err(ConfigurationReadError::StreamChanged);
        }
        let header = header_from_snapshot(session, self.ledger.header(&session.id))?;
        let header = self.ledger.record(header);
        if read.session_id == self.session_id {
            self.buffered
                .retain(|event| !SETTING_EVENTS.contains(&event.event_type()));
        }
        let update = self.accept_header(header.clone());
        Ok((header, update))
    }

    fn accept_header(&mut self, header: SessionHeader) -> SyncUpdate {
        self.ledger.cache(header.clone());
        let changes = if header.id == self.session_id {
            self.reducer
                .as_mut()
                .map(|reducer| reducer.set_header(header))
                .unwrap_or_default()
        } else {
            ChangeSet::default()
        };
        self.publish(changes)
    }

    /// Starts a session list read (`GET /v1/sessions`, one or more pages).
    #[must_use]
    pub fn begin_list_read(&self) -> ListRead {
        ListRead {
            epochs: self.ledger.epochs(),
        }
    }

    /// The headers of a finished list read. A row whose session changed while the read was in
    /// flight keeps the newer known header.
    ///
    /// # Errors
    ///
    /// A row has a status this client does not know.
    pub fn finish_list_read(
        &mut self,
        read: &ListRead,
        rows: &[SessionListItem],
    ) -> Result<SyncUpdate, ProjectionError> {
        let mut update = SyncUpdate::default();
        for row in rows {
            let started = read.epochs.get(&row.id).copied().unwrap_or_default();
            let header = match self.ledger.newer_than(&row.id, started) {
                Some(newer) => newer.clone(),
                None => header_from_list_item(row, self.ledger.header(&row.id))?,
            };
            let header = self.ledger.record(header);
            let accepted = self.accept_header(header.clone());
            update.changes.extend(accepted.changes);
            update.headers.push(header);
        }
        update.revision = self.revision;
        Ok(update)
    }

    /// A `snapshot` or `changed` frame from `WS /v1/sessions/updates`. Rows for the watched session
    /// are sparse (they never carry the model override), so one re-reads its history while the
    /// stream is attached.
    ///
    /// # Errors
    ///
    /// A row has a status this client does not know.
    pub fn handle_list_rows(
        &mut self,
        rows: &[SessionListItem],
    ) -> Result<SyncUpdate, ProjectionError> {
        let mut update = SyncUpdate::default();
        let mut hydrate_selected = false;
        for row in rows {
            let header = header_from_list_item(row, self.ledger.header(&row.id))?;
            let header = self.ledger.record(header);
            let accepted = self.accept_header(header.clone());
            update.changes.extend(accepted.changes);
            update.headers.push(header);
            hydrate_selected |= row.id == self.session_id;
        }
        if hydrate_selected && self.link == Link::Streaming {
            update.hydrate = self.request_hydration();
        }
        update.revision = self.revision;
        Ok(update)
    }

    /// A `removed` frame: the caller lost access to these sessions. Watching stops when the watched
    /// session is among them; returns whether it was.
    pub fn handle_removed(&mut self, session_ids: &[String]) -> bool {
        self.ledger.remove(session_ids);
        let watched = session_ids.contains(&self.session_id);
        if watched {
            self.stop();
        }
        watched
    }
}

#[cfg(test)]
#[path = "reducer/tests/reconcile_tests.rs"]
mod tests;
