//! History-vs-live reconciliation.

use std::collections::BTreeMap;

use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs, table};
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

pub_consts! {
    pub const MAX_REMEMBERED_BROWSER_ACTIONS: usize = 512 => "Browser action ids remembered for de-duplication across replays and reconnects.";
    pub const MAX_BUFFERED_EVENTS: usize = 1_024 => "Events buffered at most while a history read is in flight.";
    pub const TURN_EXPECTATION_MS: u64 = 30_000 => "How long a sent message shows its session working without the server reporting the turn.";
    pub const UNTITLED_SESSION: &str = "Untitled session" => "Title of a session that has none.";
    pub const PLACEHOLDER_TITLE: &str = "Conversation" => "Title of a conversation whose metadata has not loaded yet.";
    const WRAPPER_LABEL: &str = "omnigent.wrapper";
    const COLLABORATION_LABEL: &str = "omnigent.codex_native.collaboration_mode";
    const SETTING_EVENTS: &[&str] = &table! { "session.goal.updated", "session.model", "session.reasoning_effort", "session.native_reasoning_effort", "session.model_options", "session.agent_changed" };
    const TURN_EVENTS: &[&str] = &table! { "session.status", "response.created", "response.in_progress", "response.queued", "response.elicitation_request", "response.elicitation_resolved", "response.completed", "response.failed", "response.incomplete", "response.cancelled", "session.interrupted" };
}
methods! {
    fn reports_turn(event: &ServerStreamEvent) -> bool { TURN_EVENTS.contains(&event.event_type()) }
    fn is_metadata_event(kind: &str) -> bool { SETTING_EVENTS.contains(&kind) || TURN_EVENTS.contains(&kind) }
    fn reported(field: &Field<String>, target: &mut ReportedValue) {
        lut! { field; Field::Absent => {}; Field::Null => *target = ReportedValue::HarnessDefault; Field::Present(v) => *target = ReportedValue::Value { value: v.clone() }; }
    }
}
fn same_as<T: PartialEq>(field: &Field<T>, known: Option<&T>) -> bool {
    lut! { field; Field::Absent => true; Field::Null => known.is_none(); Field::Present(v) => known == Some(v); }
}
pub_structs! {
    /// Accepts snapshots of one session in increasing revision order.
    #[derive(Debug, Clone, PartialEq)] pub struct ConversationState { snapshot: ConversationSnapshot }
    #[derive(Debug, Clone, Default)] struct SettingsPatch {
        agent_id: Field<String>, harness: Field<String>, labels: Field<BTreeMap<String, String>>,
        model_override: Field<String>, base_model: Field<String>, reported_model: Field<String>,
        reported_reasoning_effort: Field<omnigent_protocol::sessions::NativeReasoningEffort>,
        reasoning_effort: Field<String>, model_options: Field<Vec<omnigent_protocol::sessions::NativeModelOption>>,
        host_id: Field<String>, host_online: Field<bool>, runner_online: Field<bool>, runner_id: Field<String>,
        host_resumable: Field<bool>, parent_id: Field<String>, routing_mode: Field<String>,
        side_chat_allowed: Field<bool>, sandbox_profile: Field<Value>,
    }
}
impl ConversationState {
    methods! {
        #[must_use] pub const fn new(snapshot: ConversationSnapshot) -> Self => "Starts from `snapshot`." { Self { snapshot } }
        #[must_use] pub const fn snapshot(&self) -> &ConversationSnapshot => "The accepted snapshot." { &self.snapshot }
        pub fn apply(&mut self, incoming: ConversationSnapshot) -> bool => "Replaces the snapshot when `incoming` is the same session with a higher revision." {
            if incoming.id() != self.snapshot.id() || incoming.revision <= self.snapshot.revision { return false; }
            self.snapshot = incoming;
            true
        }
    }
}
impl SettingsPatch {
    methods! {
        fn merge(self, prior: Option<&SessionSettings>) -> SessionSettings {
            let same_agent = same_as(&self.agent_id, prior.and_then(|p| p.agent_id.as_ref()))
                && same_as(&self.harness, prior.and_then(|p| p.harness.as_ref()));
            let mut s = choose! { same_agent => prior.cloned().unwrap_or_default(); SessionSettings::default() };
            if let Some(p) = prior {
                s.host_id.clone_from(&p.host_id);
                (s.host_online, s.runner_online, s.runner_bound, s.host_resumable, s.side_chat_allowed) = (p.host_online, p.runner_online, p.runner_bound, p.host_resumable, p.side_chat_allowed);
                s.sandbox_profile.clone_from(&p.sandbox_profile);
            }
            if self.host_id.is_reported() {
                let host = self.host_id.into_value();
                if s.host_id != host { (s.host_online, s.runner_online, s.runner_bound, s.host_resumable) = (None, None, None, None); }
                s.host_id = host;
            }
            self.host_online.apply_to(&mut s.host_online);
            self.runner_online.apply_to(&mut s.runner_online);
            if self.runner_id.is_reported() { s.runner_bound = Some(self.runner_id.value().is_some_and(|id| !id.is_empty())); }
            self.host_resumable.apply_to(&mut s.host_resumable);
            self.parent_id.apply_to(&mut s.parent_id);
            self.routing_mode.apply_to(&mut s.routing_mode);
            if let Some(&allowed) = self.side_chat_allowed.value() { s.side_chat_allowed = Some(allowed); }
            if self.sandbox_profile.is_reported() { s.sandbox_profile = self.sandbox_profile.value().and_then(SandboxProfileName::of); }
            self.agent_id.apply_to(&mut s.agent_id);
            self.harness.apply_to(&mut s.harness);
            if let Some(labels) = self.labels.is_reported().then(|| self.labels.value()) {
                s.wrapper = labels.and_then(|l| l.get(WRAPPER_LABEL).cloned());
                s.side_chat_source_id = labels.and_then(crate::session_tools::side_chat_source_id).map(str::to_owned);
                let label = |key: &str| labels.and_then(|l| l.get(key)).map(String::as_str);
                s.is_side_chat = crate::session_tools::is_side_chat(label);
                s.closed = crate::session_tools::is_closed(label);
            }
            reported(&self.model_override, &mut s.model_override);
            if crate::config::session::uses_harness_model_report(s.harness.as_deref(), s.wrapper.as_deref()) {
                if self.reported_model.is_reported() { s.observe_model(&self.reported_model); }
                else if !s.has_model_report { self.base_model.apply_to(&mut s.base_model); }
            } else { self.base_model.apply_to(&mut s.base_model); }
            if let Some(report) = ReportedValue::observation(&self.reported_reasoning_effort) { s.reported_reasoning_effort = Some(report); }
            reported(&self.reasoning_effort, &mut s.reasoning_effort);
            if self.model_options.is_reported() { s.model_options = self.model_options.into_value().unwrap_or_default(); }
            s
        }
    }
}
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
    methods! {
        fn merge(self, previous: Option<&SessionHeader>) -> Result<SessionHeader, ProjectionError> {
            let status = lut! { self.status;
                _ if self.pending => TurnStatus::NeedsResponse;
                SessionStatus::Idle | SessionStatus::Failed => TurnStatus::Idle;
                SessionStatus::Running | SessionStatus::Waiting | SessionStatus::Launching => TurnStatus::Running;
                SessionStatus::Unknown { value } => return Err(ProjectionError::UnknownStatus { session_id: self.id.to_owned(), status: value.clone() });
            };
            let title = lut! { self.title; Field::Present(t) if !t.is_empty() => t.clone(); Field::Present(_) | Field::Null => UNTITLED_SESSION.to_owned(); Field::Absent => previous.map_or_else(|| UNTITLED_SESSION.to_owned(), |p| p.title.clone()); };
            let permission_level = lut! { self.permission_level; Field::Present(l) => Some(*l); Field::Null => None; Field::Absent => previous.and_then(|p| p.permission_level); };
            let read_only = lut! { self.permission_level; Field::Present(l) => *l < 2; Field::Null => true; Field::Absent => previous.is_none_or(|p| p.read_only); };
            let workspace_file_access = self.shared_files
                .map(|shared| WorkspaceFileAccess { editor: permission_level.is_none_or(|l| l >= 2), shared })
                .or_else(|| previous.and_then(|p| p.workspace_file_access).map(|mut a| { if let Field::Present(l) = self.permission_level { a.editor = *l >= 2; } a }));
            let archived = lut! { self.archived; Field::Present(v) => *v; Field::Null => false; Field::Absent => previous.is_some_and(|p| p.archived); };
            let settings = self.settings.merge(previous.and_then(|p| p.settings.as_ref()));
            Ok(build! { SessionHeader {
                goal_observation: crate::config::session::newest_scoped_goal(settings.harness.as_deref(), settings.wrapper.as_deref(), previous.and_then(|h| h.goal_observation.as_ref()), self.goal_observation).cloned(),
                id: self.id.to_owned(), title, status, read_only, archived, permission_level, workspace_file_access,
                failure_message: self.failure_message, settings: Some(settings), sandbox_launch: None,
                metadata_revision: previous.and_then(|p| p.metadata_revision),
            } })
        }
    }
}
macro_rules! common_header_patch {
    ($src:expr, $pending:expr, $shared:expr, $failure:expr, { $($extra:tt)* }) => {
        HeaderPatch {
            goal_observation: $src.native_goal.as_ref(), id: &$src.id, status: &$src.status,
            pending: $pending, title: &$src.title, permission_level: &$src.permission_level,
            shared_files: $shared, archived: &$src.archived, failure_message: $failure,
            settings: SettingsPatch {
                agent_id: $src.agent_id.clone(), harness: $src.harness.clone(), labels: $src.labels.clone(),
                reported_reasoning_effort: $src.reported_reasoning_effort.clone(),
                reasoning_effort: $src.reasoning_effort.clone(), host_id: $src.host_id.clone(),
                host_online: $src.host_online.clone(), runner_online: $src.runner_online.clone(),
                runner_id: $src.runner_id.clone(), parent_id: $src.parent_session_id.clone(), $($extra)*
            },
        }
    };
}
methods! {
    pub fn header_from_snapshot(session: &SessionSnapshot, previous: Option<&SessionHeader>) -> Result<SessionHeader, ProjectionError> => "The header of a full session read, merged onto what is known.\n# Errors\nThe session status is one this client does not know." {
        let previous = previous.filter(|h| h.id == session.id);
        let shared = Some(session.share_workspace_files.value().copied().unwrap_or(false));
        common_header_patch!(session, !session.pending_elicitations.is_empty(), shared, session.failure_message().map(str::to_owned), {
            model_override: session.model_override.clone(), base_model: session.llm_model.clone(),
            reported_model: session.reported_model.clone(), model_options: session.model_options.clone(),
            host_resumable: session.host_resumable.clone(), routing_mode: session.cost_control_mode_override.clone(),
            side_chat_allowed: session.side_chat_allowed.clone(), sandbox_profile: session.sandbox_profile.clone(),
        }).merge(previous)
    }
    pub fn header_from_list_item(row: &SessionListItem, previous: Option<&SessionHeader>) -> Result<SessionHeader, ProjectionError> => "The header of a session list row (REST page or WebSocket frame), merged onto what is known.\n# Errors\nThe session status is one this client does not know." {
        let previous = previous.filter(|h| h.id == row.id);
        let failure_message = (row.status == SessionStatus::Failed).then(|| previous.and_then(|p| p.failure_message.clone()).unwrap_or_else(|| DEFAULT_FAILURE_MESSAGE.to_owned()));
        let pending = row.pending_elicitations_count.value().is_some_and(|c| *c > 0);
        common_header_patch!(row, pending, None, failure_message, { ..SettingsPatch::default() }).merge(previous)
    }
    #[must_use] pub fn event_state_from_snapshot(session: &SessionSnapshot) -> SessionEventState => "The sparse session metadata a snapshot reports." {
        let todos = session.todos.value().map(|t| SessionTodosEvent { conversation_id: None, todos: t.clone() }.valid_todos());
        let mcp_startup = session.mcp_startup.value().map(|s| { let mut s = s.clone(); s.retain(|_, v| !matches!(v.status, McpStartupStatus::Unknown { .. })); s });
        let collaboration_mode = session.labels.value().and_then(|l| l.get(COLLABORATION_LABEL).cloned());
        build! { SessionEventState {
            status: Some(session.status.as_str().to_owned()),
            background_task_count: session.background_task_count.value().copied(),
            background_tasks: session.background_task_count.value().is_some().then(|| session.background_tasks.value().cloned().unwrap_or_default()),
            context_tokens: session.last_total_tokens.value().copied(),
            context_window: session.context_window.value().copied().filter(|w| *w > 0),
            total_cost_usd: session.total_cost_usd.value().copied().filter(|c| c.is_finite() && *c >= 0.0),
            usage_by_model: session.usage_by_model.value().cloned(),
            cost_hidden: session.cost_hidden.value().copied(), todos, mcp_startup,
            terminal_pending: session.terminal_pending.value().copied(),
            sandbox: session.sandbox_status.value().cloned(),
            sandbox_settled: matches!(session.sandbox_status, Field::Null).then_some(true),
            collaboration_mode, ..SessionEventState::default()
        } }
    }
    pub fn history_rows(items: &[ConversationItem]) -> Result<Vec<Row>, ProjectionError> => "Rows for history items in chronological order, de-duplicated by item id.\n# Errors\nAn item cannot be shown (see [`project_item`])." {
        project_history_rows(items.iter(), &answered_cards::tool_outputs(items.iter()))
    }
    pub fn history_snapshot(session: &SessionSnapshot, items: &[ConversationItem], header: SessionHeader) -> Result<ConversationSnapshot, ProjectionError> => "The authoritative conversation for a session read plus its history (chronological).\n# Errors\nAn item cannot be shown (see [`project_item`])." {
        let decisions = session.pending_elicitations.iter().map(|r| Decision::pending(r.clone(), &session.id)).collect();
        let mut rows = history_rows(items)?;
        LiveReducer::place_failed_inputs(&mut rows, &session.failed_inputs, items.iter());
        Ok(build! { ConversationSnapshot { revision: 0, header, rows, decisions, event_state: event_state_from_snapshot(session) } })
    }
    fn in_scope(cid: Option<&str>, session_id: &str) -> bool { cid.is_none_or(|scope| scope == session_id) }
    fn scoped_effort(event: &ServerStreamEvent, session_id: &str) -> Option<ReportedValue> {
        lut! { event; ServerStreamEvent::SessionNativeReasoningEffort(r) if in_scope(r.conversation_id.as_deref(), session_id) => ReportedValue::observation(&r.reported_reasoning_effort); _ => None; }
    }
}
fn project_history_rows<'a>(
    items: impl Iterator<Item = &'a ConversationItem>,
    outputs: &BTreeMap<&str, &omnigent_protocol::items::ToolOutput>,
) -> Result<Vec<Row>, ProjectionError> {
    let (mut cards, mut rows, mut positions) = (
        BTreeMap::new(),
        Vec::with_capacity(items.size_hint().0),
        BTreeMap::new(),
    );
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
            .flat_map(|r| {
                cards
                    .remove(r.id.as_str())
                    .into_iter()
                    .chain(std::iter::once(r))
            })
            .collect();
    }
    Ok(rows)
}
fn scoped_model<'a>(event: &'a ServerStreamEvent, session_id: &str) -> Option<&'a Field<String>> {
    lut! { event; ServerStreamEvent::SessionModel(r) if in_scope(r.conversation_id.as_deref(), session_id) && r.model.is_reported() => Some(&r.model); _ => None; }
}
pub_structs! {
    /// Per-session metadata epochs and the latest known headers.
    #[derive(Debug, Clone, Default)] pub struct MetadataLedger { epochs: BTreeMap<String, u64>, headers: BTreeMap<String, SessionHeader>, revision: u64 }
}
impl MetadataLedger {
    methods! {
        #[must_use] pub fn epoch(&self, session_id: &str) -> u64 => "The session's current epoch." { self.epochs.get(session_id).copied().unwrap_or_default() }
        #[must_use] pub fn epochs(&self) -> BTreeMap<String, u64> => "Every session's epoch." { self.epochs.clone() }
        #[must_use] pub fn header(&self, session_id: &str) -> Option<&SessionHeader> => "The latest known header." { self.headers.get(session_id) }
        fn bump(&mut self, session_id: &str) { let e = self.epochs.entry(session_id.to_owned()).or_default(); *e = e.wrapping_add(1); }
        pub fn record_event(&mut self, session_id: &str, event: &ServerStreamEvent) => "Notes a stream event on `session_id`'s stream." {
            lut! { event;
                ServerStreamEvent::SessionGoalUpdated(report) => {
                    if report.conversation_id != session_id { return; }
                    if let Some(h) = self.headers.get_mut(session_id) { h.merge_goal(Some(&report.observation)); }
                };
                ServerStreamEvent::SessionModel(_) => {
                    let Some(model) = scoped_model(event, session_id) else { return; };
                    if let Some(s) = self.headers.get_mut(session_id).and_then(|h| h.settings.as_mut()) { s.observe_model(model); }
                };
                _ => if let Some(effort) = scoped_effort(event, session_id) && let Some(s) = self.headers.get_mut(session_id).and_then(|h| h.settings.as_mut()) {
                    s.reported_reasoning_effort = Some(effort);
                };
            }
            if is_metadata_event(event.event_type()) { self.bump(session_id); }
        }
        pub fn record(&mut self, mut header: SessionHeader) -> SessionHeader => "Stamps a freshly read header with the next metadata revision." {
            let changed = self.headers.get(&header.id).is_none_or(|k| k.settings != header.settings || k.status != header.status || k.read_only != header.read_only || k.workspace_file_access != header.workspace_file_access || k.archived != header.archived);
            if changed { self.bump(&header.id); }
            self.revision = self.revision.wrapping_add(1);
            header.metadata_revision = Some(self.revision);
            header
        }
        pub fn cache(&mut self, header: SessionHeader) => "Caches `header` as the latest known." { self.headers.insert(header.id.clone(), header); }
        pub fn remove(&mut self, session_ids: &[String]) => "Forgets sessions the caller lost access to." { for id in session_ids { self.bump(id); self.headers.remove(id); } }
        #[must_use] pub fn newer_than(&self, session_id: &str, epoch: u64) -> Option<&SessionHeader> => "The cached header when the session changed since `epoch`." {
            (self.epoch(session_id) != epoch).then(|| self.header(session_id)).flatten()
        }
    }
}
pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct HydrationRequest { pub session_id: String, generation: u64, ticket: u64, epoch: u64 }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ConfigurationRead { pub session_id: String, generation: u64, epoch: u64 }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ListRead { epochs: BTreeMap<String, u64> }
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct SyncUpdate {
        pub changes: ChangeSet, pub effects: Effects, pub hydrate: Option<HydrationRequest>, pub headers: Vec<SessionHeader>, pub revision: u64,
    }
    /// The live state of the watched conversation and the hydration handoff around it.
    #[derive(Debug, Clone, Default)] pub struct ConversationSync {
        session_id: String, generation: u64, link: Link, reducer: Option<LiveReducer>,
        displaced: Option<ConversationSnapshot>, hydration: Hydration, next_ticket: u64,
        baseline: Option<LiveReducer>, buffered: Vec<ServerStreamEvent>, ledger: MetadataLedger,
        revision: u64, browser_actions: std::collections::VecDeque<String>,
        older: older::OlderHistory, expected_turn: Option<u64>,
    }
}
pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum SyncError {
        #[error(transparent)] Reducer(#[from] ReducerError),
        #[error(transparent)] Projection(#[from] ProjectionError),
        #[error("more than {limit} events arrived while history was loading")] BufferOverflow { limit: usize }
    }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum ConfigurationReadError {
        #[error("settings changed elsewhere while they were being read")] ChangedElsewhere,
        #[error("the conversation stream changed while settings were being read")] StreamChanged,
        #[error("asked for session `{expected}` but the server answered for `{received}`")] WrongSession { expected: String, received: String },
        #[error(transparent)] Projection(#[from] ProjectionError)
    }
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq)] enum Link { Stopped, #[default] Watching, Streaming }
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq)] enum Hydration { #[default] Idle, InFlight { ticket: u64, again: bool } }
}
impl ConversationSync {
    methods! {
        #[must_use] pub fn new(session_id: impl Into<String>) -> Self => "Starts watching `session_id` (no stream yet)." { Self { session_id: session_id.into(), ..Self::default() } }
        #[must_use] pub fn session_id(&self) -> &str => "The watched session." { &self.session_id }
        #[must_use] pub const fn reducer(&self) -> Option<&LiveReducer> => "The live reducer, once there is one." { self.reducer.as_ref() }
        #[must_use] pub fn published(&self) -> Option<&ConversationSnapshot> => "The conversation as last published: the live state, or the state shown before a reconnect." { self.reducer.as_ref().map(LiveReducer::snapshot).or(self.displaced.as_ref()) }
        #[must_use] pub const fn ledger(&self) -> &MetadataLedger => "The metadata ledger." { &self.ledger }
        #[must_use] pub const fn is_hydrating(&self) -> bool => "A history read is in flight." { matches!(self.hydration, Hydration::InFlight { .. }) }
        #[must_use] pub const fn hydration_requested_again(&self) -> bool => "Another history read was requested while one was in flight." { matches!(self.hydration, Hydration::InFlight { again: true, .. }) }
        #[must_use] pub fn buffered_event_types(&self) -> Vec<&str> => "The types of the events buffered for the in-flight history read." { self.buffered.iter().map(ServerStreamEvent::event_type).collect() }
        fn publish(&mut self, mut changes: ChangeSet) -> SyncUpdate {
            if let Some(h) = changes.header.as_mut() { self.show_expected_turn(h); }
            if !changes.is_empty() { self.revision += 1; }
            build! { SyncUpdate { changes, revision: self.revision, ..SyncUpdate::default() } }
        }
        #[must_use] pub fn shown_header(&self) -> Option<SessionHeader> => "The header as shown: the published one, working while a sent message's turn is expected." {
            let mut h = self.published()?.header.clone();
            self.show_expected_turn(&mut h);
            Some(h)
        }
        fn show_expected_turn(&self, header: &mut SessionHeader) { if self.expected_turn.is_some() && header.status == TurnStatus::Idle { header.status = TurnStatus::Running; } }
        fn shown_status(&self) -> Option<TurnStatus> {
            let mut h = self.reducer.as_ref()?.snapshot().header.clone();
            self.show_expected_turn(&mut h);
            Some(h.status)
        }
        pub fn expect_turn(&mut self, expectation: u64) -> SyncUpdate => "A message was sent: the idle conversation shows working until the server reports the turn." {
            let idle = self.reducer.as_ref().is_some_and(|r| r.snapshot().header.status == TurnStatus::Idle);
            if self.link == Link::Stopped || !idle { return SyncUpdate::default(); }
            self.expected_turn = Some(expectation);
            self.publish_shown_status(Some(TurnStatus::Idle))
        }
        pub fn end_turn_expectation(&mut self, expectation: u64) -> SyncUpdate => "The send behind `expectation` was refused, or its time ran out." {
            if self.expected_turn != Some(expectation) { return SyncUpdate::default(); }
            let shown = self.shown_status();
            self.expected_turn = None;
            self.publish_shown_status(shown)
        }
        fn reports_turn_outcome(&self, event: &ServerStreamEvent) -> bool {
            lut! { event.event_type();
                "session.status" | "session.interrupted" | "response.failed" | "response.incomplete" | "response.cancelled" => true;
                "response.completed" => !self.reducer.as_ref().is_some_and(LiveReducer::is_native_session);
                _ => false;
            }
        }
        fn publish_shown_status(&mut self, before: Option<TurnStatus>) -> SyncUpdate {
            let changes = lut! { &self.reducer; Some(r) if self.shown_status() != before => build! { ChangeSet { header: Some(r.snapshot().header.clone()), ..ChangeSet::default() } }; _ => ChangeSet::default(); };
            self.publish(changes)
        }
        pub fn adopt(&mut self, snapshot: ConversationSnapshot) -> SyncUpdate => "Installs a conversation loaded before the stream (for example a cached first page)." {
            let changes = self.replace_reducer(LiveReducer::new(snapshot));
            self.publish(changes)
        }
        fn replace_reducer(&mut self, next: LiveReducer) -> ChangeSet {
            let changes = self.changes_to(&next);
            self.reducer = Some(next);
            self.displaced = None;
            changes
        }
        fn changes_to(&self, next: &LiveReducer) -> ChangeSet {
            let ns = next.snapshot();
            let mut c = build! { ChangeSet { rows: diff_rows(&[], &ns.rows), header: Some(ns.header.clone()), decisions: Some(ns.decisions.clone()), sections: Some(next.sections().to_vec()) } };
            if let Some(old) = self.published() {
                c.rows = diff_rows(&old.rows, &ns.rows);
                c.header = (old.header != ns.header).then(|| ns.header.clone());
                c.decisions = (old.decisions != ns.decisions).then(|| ns.decisions.clone());
                c.sections = (sections(&old.event_state) != next.sections()).then(|| next.sections().to_vec());
            }
            c
        }
        fn fresh_reducer(&self) -> LiveReducer {
            LiveReducer::new(self.displaced.as_ref().map_or_else(
                || ConversationSnapshot::new(self.ledger.header(&self.session_id).cloned().unwrap_or_else(|| { let mut h = SessionHeader::new(self.session_id.clone(), PLACEHOLDER_TITLE); h.read_only = true; h })),
                |old| { let mut old = old.clone(); old.rows.retain(|r| !r.is_ephemeral()); old },
            ))
        }
        pub fn open_stream(&mut self) -> HydrationRequest => "The stream (re)connected: start a fresh reducer and read history." {
            self.link = Link::Streaming;
            if let Some(r) = self.reducer.take() { self.displaced = Some(r.into_snapshot()); }
            self.buffered.clear();
            self.baseline = None;
            self.new_request()
        }
        pub fn close_stream(&mut self) => "The stream ended or failed; the in-flight history read is abandoned." {
            if self.link == Link::Streaming { self.link = Link::Watching; }
            self.hydration = Hydration::Idle;
            self.baseline = None;
            self.buffered.clear();
        }
        pub fn stop(&mut self) => "Stops watching: later events, hydrations and reads for this generation are dropped." {
            self.close_stream();
            self.link = Link::Stopped;
            self.generation += 1;
            (self.reducer, self.displaced, self.expected_turn) = (None, None, None);
            self.older.clear();
        }
        fn new_request(&mut self) -> HydrationRequest {
            self.next_ticket += 1;
            self.hydration = Hydration::InFlight { ticket: self.next_ticket, again: false };
            build! { HydrationRequest { session_id: self.session_id.clone(), generation: self.generation, ticket: self.next_ticket, epoch: self.ledger.epoch(&self.session_id) } }
        }
        pub fn request_hydration(&mut self) -> Option<HydrationRequest> => "Asks for a history read (after a mutation, a reconcile effect or a sparse list change)." {
            if self.link == Link::Stopped { return None; }
            if let Hydration::InFlight { again, .. } = &mut self.hydration { *again = true; return None; }
            self.buffered.clear();
            self.baseline.clone_from(&self.reducer);
            Some(self.new_request())
        }
        fn is_current(&self, req: &HydrationRequest) -> bool {
            self.link != Link::Stopped && req.generation == self.generation && req.session_id == self.session_id && matches!(self.hydration, Hydration::InFlight { ticket, .. } if ticket == req.ticket)
        }
        pub fn hydration_failed(&mut self, request: &HydrationRequest) -> bool => "The history read for `request` failed." {
            if !self.is_current(request) { return false; }
            self.close_stream();
            true
        }
        pub fn handle_event(&mut self, value: Value) -> Result<SyncUpdate, SyncError> => "Applies one stream event payload (the SSE `data:` JSON).\n# Errors\nThe event does not decode or apply ([`SyncError::Reducer`]), or too many events arrived during one history read ([`SyncError::BufferOverflow`])." {
            if self.link == Link::Stopped { return Ok(SyncUpdate::default()); }
            let Some(event) = decode_event(value, &self.session_id).map_err(ReducerError::from)? else { return Ok(SyncUpdate::default()); };
            if self.is_hydrating() && self.buffered.len() >= MAX_BUFFERED_EVENTS { return Err(SyncError::BufferOverflow { limit: MAX_BUFFERED_EVENTS }); }
            let shown_before = self.shown_status();
            let (mut reducer, mut changes) = if let Some(r) = self.reducer.take() { (r, ChangeSet::default()) } else {
                let fresh = self.fresh_reducer();
                let c = self.changes_to(&fresh);
                self.displaced = None;
                (fresh, c)
            };
            let applied = reducer.apply(&event);
            self.reducer = Some(reducer);
            let mut outcome = applied?;
            self.older.settle_startup(&event);
            self.ledger.record_event(&self.session_id, &event);
            if let Some(req) = &outcome.effects.browser_action {
                if self.browser_actions.contains(&req.action_id) { outcome.effects.browser_action = None; }
                else {
                    if self.browser_actions.len() >= MAX_REMEMBERED_BROWSER_ACTIONS { self.browser_actions.pop_front(); }
                    self.browser_actions.push_back(req.action_id.clone());
                }
            }
            changes.extend(outcome.changes);
            if self.expected_turn.is_some() && self.reports_turn_outcome(&event) {
                self.expected_turn = None;
                if changes.header.is_none() && self.shown_status() != shown_before { changes.header = self.published().map(|s| s.header.clone()); }
            }
            if self.is_hydrating() { self.buffered.push(event); }
            let hydrate = outcome.effects.reconcile.then(|| self.request_hydration()).flatten();
            let mut update = self.publish(changes);
            (update.effects, update.hydrate) = (outcome.effects, hydrate);
            Ok(update)
        }
        pub fn finish_hydration(&mut self, request: &HydrationRequest, session: &SessionSnapshot, items: &[ConversationItem]) -> Result<SyncUpdate, SyncError> => "[`Self::finish_hydration_page`] for a read that holds the whole history.\n# Errors\nAs [`Self::finish_hydration_page`]." {
            self.finish_hydration_page(request, session, items, None)
        }
        pub fn finish_hydration_page(&mut self, request: &HydrationRequest, session: &SessionSnapshot, items: &[ConversationItem], older_cursor: Option<&str>) -> Result<SyncUpdate, SyncError> => "The history read for `request` finished with `session`, its newest `items` (chronological) and the cursor for older items.\n# Errors\nThe read cannot be shown or a buffered event no longer applies." {
            if !self.is_current(request) || session.id != self.session_id { return Ok(SyncUpdate::default()); }
            let header = self.hydrated_header(request, session)?;
            let mut older = self.older.clone();
            let items = older.compose_snapshot(session, items, older_cursor);
            let authoritative = history_snapshot(session, &items, header)?;
            let mut current = self.baseline.clone().map_or_else(|| LiveReducer::new(authoritative.clone()), |mut b| { b.reconcile(authoritative.clone()); b });
            let mut again = self.hydration_requested_again();
            for event in &self.buffered {
                let effects = current.apply(event)?.effects;
                older.settle_startup(event);
                again |= effects.reconcile;
            }
            let mut header = authoritative.header;
            header.merge_goal(current.snapshot().header.goal_observation.as_ref());
            if self.buffered.iter().any(reports_turn) { header.status = current.snapshot().header.status; }
            if let Some(settings) = &mut header.settings {
                for event in &self.buffered {
                    if let Some(model) = scoped_model(event, &self.session_id) { settings.observe_model(model); }
                    if let Some(effort) = scoped_effort(event, &self.session_id) { settings.reported_reasoning_effort = Some(effort); }
                }
            }
            let header = self.ledger.record(header);
            self.ledger.cache(header.clone());
            current.set_header(header);
            self.buffered.clear();
            (self.baseline, self.hydration, self.older) = (None, Hydration::Idle, older);
            let changes = lut! { self.reducer.as_mut();
                Some(live) => { let mut r = current.into_snapshot(); r.rows.retain(|row| !row.is_ephemeral()); live.reconcile(r) };
                None => self.replace_reducer(current);
            };
            if self.reducer.as_ref().is_some_and(|r| r.snapshot().header.status != TurnStatus::Idle) { self.expected_turn = None; }
            let hydrate = again.then(|| self.request_hydration()).flatten();
            let mut update = self.publish(changes);
            update.hydrate = hydrate;
            Ok(update)
        }
        fn hydrated_header(&self, request: &HydrationRequest, session: &SessionSnapshot) -> Result<SessionHeader, SyncError> {
            let read = header_from_snapshot(session, self.ledger.header(&session.id))?;
            Ok(lut! { self.ledger.newer_than(&session.id, request.epoch);
                Some(newer) => build! { SessionHeader {
                    status: read.status,
                    workspace_file_access: newer.workspace_file_access.or_else(|| read.workspace_file_access.map(|mut a| { if let Some(l) = newer.permission_level { a.editor = l >= 2; } a })),
                    ..newer.clone()
                } };
                None => read;
            })
        }
        pub fn set_changed_files(&mut self, environment: &str, files: crate::reducer::ChangedFiles) -> SyncUpdate => "Records the result of a changed-files fetch for `environment` of the watched session." {
            let changes = self.reducer.as_mut().map(|r| r.set_changed_files(environment, files)).unwrap_or_default();
            self.publish(changes)
        }
        #[must_use] pub fn begin_configuration_read(&self, session_id: &str) -> ConfigurationRead => "Starts a configuration read of `session_id` (`GET /v1/sessions/{id}`)." {
            build! { ConfigurationRead { session_id: session_id.to_owned(), generation: self.generation, epoch: self.ledger.epoch(session_id) } }
        }
        pub fn finish_configuration_read(&mut self, read: &ConfigurationRead, session: &SessionSnapshot) -> Result<(SessionHeader, SyncUpdate), ConfigurationReadError> => "Accepts a configuration read unless anything that could change the configuration was observed while it was in flight.\n# Errors\n[`ConfigurationReadError::ChangedElsewhere`] when the configuration may have changed during the read; nothing is cached." {
            if session.id != read.session_id { return Err(ConfigurationReadError::WrongSession { expected: read.session_id.clone(), received: session.id.clone() }); }
            if read.epoch != self.ledger.epoch(&read.session_id) { return Err(ConfigurationReadError::ChangedElsewhere); }
            if read.generation != self.generation { return Err(ConfigurationReadError::StreamChanged); }
            let header = self.ledger.record(header_from_snapshot(session, self.ledger.header(&session.id))?);
            if read.session_id == self.session_id { self.buffered.retain(|e| !SETTING_EVENTS.contains(&e.event_type())); }
            let update = self.accept_header(header.clone());
            Ok((header, update))
        }
        fn accept_header(&mut self, header: SessionHeader) -> SyncUpdate {
            self.ledger.cache(header.clone());
            let changes = choose! { header.id == self.session_id => self.reducer.as_mut().map(|r| r.set_header(header)).unwrap_or_default(); ChangeSet::default() };
            self.publish(changes)
        }
        #[must_use] pub fn begin_list_read(&self) -> ListRead => "Starts a session list read (`GET /v1/sessions`, one or more pages)." { ListRead { epochs: self.ledger.epochs() } }
        pub fn finish_list_read(&mut self, read: &ListRead, rows: &[SessionListItem]) -> Result<SyncUpdate, ProjectionError> => "The headers of a finished list read.\n# Errors\nA row has a status this client does not know." {
            self.apply_list_rows(rows, Some(&read.epochs), false)
        }
        pub fn handle_list_rows(&mut self, rows: &[SessionListItem]) -> Result<SyncUpdate, ProjectionError> => "A `snapshot` or `changed` frame from `WS /v1/sessions/updates`.\n# Errors\nA row has a status this client does not know." {
            self.apply_list_rows(rows, None, true)
        }
        fn apply_list_rows(&mut self, rows: &[SessionListItem], started_epochs: Option<&BTreeMap<String, u64>>, hydrate_if_selected: bool) -> Result<SyncUpdate, ProjectionError> {
            let (mut update, mut hydrate_selected) = (SyncUpdate::default(), false);
            for row in rows {
                let newer = started_epochs.and_then(|e| self.ledger.newer_than(&row.id, e.get(&row.id).copied().unwrap_or_default()).cloned());
                let header = match newer { Some(h) => h, None => header_from_list_item(row, self.ledger.header(&row.id))? };
                let header = self.ledger.record(header);
                let accepted = self.accept_header(header.clone());
                update.changes.extend(accepted.changes);
                update.headers.push(header);
                hydrate_selected |= hydrate_if_selected && row.id == self.session_id;
            }
            if hydrate_selected && self.link == Link::Streaming { update.hydrate = self.request_hydration(); }
            update.revision = self.revision;
            Ok(update)
        }
        pub fn handle_removed(&mut self, session_ids: &[String]) -> bool => "A `removed` frame: the caller lost access to these sessions." {
            self.ledger.remove(session_ids);
            let watched = session_ids.contains(&self.session_id);
            if watched { self.stop(); }
            watched
        }
    }
}

#[cfg(test)]
#[path = "reducer/tests/reconcile_tests.rs"]
mod tests;
