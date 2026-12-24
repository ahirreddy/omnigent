//! `ConversationSync` object managing the live reducer and history-vs-live handoff.

use std::fmt;
use std::sync::{Arc, Mutex};

use omnigent_core::reconcile as core;
use omnigent_core::reducer::{self, ChangeSet};
use omnigent_protocol::{ConversationItem, FromWire, SessionListItem, SessionSnapshot};
use serde_json::Value;

use crate::decisions::DecisionCard;
use crate::engine::lock;
use crate::errors::{CoreError, core_error};
use crate::macros::{debug_name, ffi_records, map_struct, map_vec};
use crate::remote_browser::BrowserActionRequest;
use crate::transcript::{EventSection, Row, SessionHeader, TranscriptChange};

fn decode_error(context: &str, error: &impl fmt::Display) -> CoreError {
    CoreError::Decode {
        message: format!("{context}: {error}"),
    }
}

/// An in-flight history hydration token.
#[derive(uniffi::Object)]
pub struct HydrationRequest {
    pub(crate) inner: core::HydrationRequest,
}

impl fmt::Debug for HydrationRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("HydrationRequest")
            .field("session_id", &self.inner.session_id)
            .finish_non_exhaustive()
    }
}

#[uniffi::export]
impl HydrationRequest {
    /// The session to read.
    pub fn session_id(&self) -> String {
        self.inner.session_id.clone()
    }
}

/// A configuration read token in flight.
#[derive(uniffi::Object)]
pub struct ConfigurationRead {
    inner: core::ConfigurationRead,
}

impl fmt::Debug for ConfigurationRead {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ConfigurationRead")
            .field("session_id", &self.inner.session_id)
            .finish_non_exhaustive()
    }
}

/// A session-list read token in flight.
#[derive(uniffi::Object)]
pub struct ListRead {
    inner: core::ListRead,
}

debug_name!(ListRead);

ffi_records! {
    /// Host side effects of an applied sync event.
    [Clone, PartialEq, Eq]
    pub struct SyncEffects {
        changed: bool, reconcile: bool, consumed_item_id: Option<String>,
        consumed_pending_id: Option<String>, error: Option<String>,
        changed_files_environment: Option<String>,
        #[uniffi(default)] browser_action: Option<BrowserActionRequest>,
    }
    /// What one sync input changed and requests next.
    []
    pub struct SyncUpdate {
        change: Option<TranscriptChange>, decisions: Option<Vec<DecisionCard>>,
        effects: SyncEffects, hydrate: Option<Arc<HydrationRequest>>,
        headers: Vec<SessionHeader>, revision: u64,
    }
}

pub(crate) struct Applied {
    pub(crate) change: Option<TranscriptChange>,
    pub(crate) decisions: Option<Vec<DecisionCard>>,
    pub(crate) effects: reducer::Effects,
    pub(crate) hydrate: Option<core::HydrationRequest>,
    pub(crate) revision: u64,
}

pub(crate) fn decisions_of(changes: &ChangeSet, session_id: &str) -> Option<Vec<DecisionCard>> {
    changes.decisions.as_ref().map(|decisions| {
        decisions
            .iter()
            .map(|decision| DecisionCard::from_reducer(decision, session_id))
            .collect()
    })
}

impl Applied {
    fn new(update: core::SyncUpdate, session_id: &str) -> Self {
        Self {
            change: TranscriptChange::from_changes(&update.changes),
            decisions: decisions_of(&update.changes, session_id),
            effects: update.effects,
            hydrate: update.hydrate,
            revision: update.revision,
        }
    }
}

impl SyncUpdate {
    fn new(update: core::SyncUpdate, session_id: &str) -> Self {
        let headers = map_vec(update.headers.clone());
        let applied = Applied::new(update, session_id);
        let effects = applied.effects;
        Self {
            change: applied.change,
            decisions: applied.decisions,
            effects: map_struct!(effects => SyncEffects {
                same: [changed, reconcile, consumed_item_id, consumed_pending_id, error, changed_files_environment],
                opt_into: [browser_action],
            }),
            hydrate: applied
                .hydrate
                .map(|inner| Arc::new(HydrationRequest { inner })),
            headers,
            revision: applied.revision,
        }
    }
}

/// Live state of one watched conversation.
#[derive(uniffi::Object)]
pub struct ConversationSync {
    session_id: String,
    inner: Mutex<core::ConversationSync>,
}

impl fmt::Debug for ConversationSync {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ConversationSync")
            .field("session_id", &self.session_id)
            .finish_non_exhaustive()
    }
}

fn decode_array<T: FromWire>(
    json: &str,
    plural: &str,
    singular: &str,
) -> Result<Vec<T>, CoreError> {
    let value: Value = serde_json::from_str(json).map_err(|error| decode_error(plural, &error))?;
    let Value::Array(items) = value else {
        return Err(CoreError::Decode {
            message: format!("{plural}: not a JSON array"),
        });
    };
    items
        .into_iter()
        .map(|item| T::from_value(item).map_err(|error| decode_error(singular, &error)))
        .collect()
}

impl ConversationSync {
    pub(crate) fn create(session_id: &str) -> Arc<Self> {
        Arc::new(Self {
            session_id: session_id.to_owned(),
            inner: Mutex::new(core::ConversationSync::new(session_id)),
        })
    }

    pub(crate) fn open_stream_raw(&self) -> core::HydrationRequest {
        lock(&self.inner).open_stream()
    }

    pub(crate) fn request_hydration_raw(&self) -> Option<core::HydrationRequest> {
        lock(&self.inner).request_hydration()
    }

    pub(crate) fn hydration_failed_raw(&self, request: &core::HydrationRequest) -> bool {
        lock(&self.inner).hydration_failed(request)
    }

    pub(crate) fn handle_event_raw(&self, value: Value) -> Result<Applied, core::SyncError> {
        Ok(Applied::new(
            lock(&self.inner).handle_event(value)?,
            &self.session_id,
        ))
    }

    pub(crate) fn close_stream_raw(&self) {
        lock(&self.inner).close_stream();
    }

    pub(crate) fn expect_turn_raw(&self, expectation: u64) -> Applied {
        Applied::new(lock(&self.inner).expect_turn(expectation), &self.session_id)
    }

    pub(crate) fn end_turn_expectation_raw(&self, expectation: u64) -> Applied {
        Applied::new(
            lock(&self.inner).end_turn_expectation(expectation),
            &self.session_id,
        )
    }

    pub(crate) fn stop_raw(&self) {
        lock(&self.inner).stop();
    }

    pub(crate) fn handle_removed_raw(&self, ids: &[String]) -> bool {
        lock(&self.inner).handle_removed(ids)
    }

    pub(crate) fn finish_hydration_raw(
        &self,
        request: &core::HydrationRequest,
        session: &SessionSnapshot,
        items: &[ConversationItem],
        older_cursor: Option<&str>,
    ) -> Result<Applied, CoreError> {
        let update = lock(&self.inner)
            .finish_hydration_page(request, session, items, older_cursor)
            .map_err(core_error)?;
        Ok(Applied::new(update, &self.session_id))
    }

    pub(crate) fn history_paging_raw(&self) -> core::HistoryPaging {
        lock(&self.inner).history_paging()
    }

    pub(crate) fn has_published_raw(&self) -> bool {
        lock(&self.inner).published().is_some()
    }

    pub(crate) fn saved_conversation_raw(
        &self,
        now: u64,
        session: SessionSnapshot,
        streamed: &[ConversationItem],
    ) -> omnigent_core::message_cache::SavedConversation {
        lock(&self.inner).saved_conversation(now, session, streamed)
    }

    pub(crate) fn restore_saved_raw(
        &self,
        saved: &omnigent_core::message_cache::SavedConversation,
    ) -> Result<Applied, CoreError> {
        let update = lock(&self.inner).restore_saved(saved).map_err(core_error)?;
        Ok(Applied::new(update, &self.session_id))
    }

    pub(crate) fn transcript_row_count_raw(&self) -> usize {
        lock(&self.inner)
            .published()
            .map_or(0, |snapshot| snapshot.transcript_rows().count())
    }

    pub(crate) fn next_older_history_raw(&self) -> Option<core::OlderHistoryRequest> {
        lock(&self.inner).next_older_history()
    }

    pub(crate) fn begin_older_history_raw(&self) -> Option<core::OlderHistoryRequest> {
        lock(&self.inner).begin_older_history()
    }

    pub(crate) fn older_history_failed_raw(&self, request: &core::OlderHistoryRequest) -> bool {
        lock(&self.inner).older_history_failed(request)
    }

    pub(crate) fn finish_older_history_raw(
        &self,
        request: &core::OlderHistoryRequest,
        items: &[ConversationItem],
        next_cursor: Option<&str>,
    ) -> Result<Applied, CoreError> {
        let update = lock(&self.inner)
            .finish_older_history(request, items, next_cursor)
            .map_err(core_error)?;
        Ok(Applied::new(update, &self.session_id))
    }

    pub(crate) fn handle_list_rows_raw(
        &self,
        rows: &[SessionListItem],
    ) -> Result<Applied, CoreError> {
        let update = lock(&self.inner)
            .handle_list_rows(rows)
            .map_err(|error| core_error(core::SyncError::from(error)))?;
        Ok(Applied::new(update, &self.session_id))
    }

    pub(crate) fn terminal_pending_raw(&self) -> bool {
        lock(&self.inner)
            .published()
            .and_then(|snapshot| snapshot.event_state.terminal_pending)
            .unwrap_or(false)
    }

    pub(crate) fn set_changed_files_raw(
        &self,
        environment: &str,
        files: reducer::ChangedFiles,
    ) -> Applied {
        Applied::new(
            lock(&self.inner).set_changed_files(environment, files),
            &self.session_id,
        )
    }
}

#[uniffi::export]
impl ConversationSync {
    /// Starts watching `session_id`.
    #[uniffi::constructor]
    pub fn new(session_id: String) -> Arc<Self> {
        Self::create(&session_id)
    }

    /// Returns the watched session id.
    pub fn session_id(&self) -> String {
        self.session_id.clone()
    }

    /// Opens a fresh reducer and returns a hydration request token.
    pub fn open_stream(&self) -> Arc<HydrationRequest> {
        Arc::new(HydrationRequest {
            inner: self.open_stream_raw(),
        })
    }

    /// Ends the stream and abandons any in-flight hydration.
    pub fn close_stream(&self) {
        lock(&self.inner).close_stream();
    }

    /// Stops watching this conversation.
    pub fn stop(&self) {
        lock(&self.inner).stop();
    }

    /// Requests a history read if none is currently in flight.
    pub fn request_hydration(&self) -> Option<Arc<HydrationRequest>> {
        self.request_hydration_raw()
            .map(|inner| Arc::new(HydrationRequest { inner }))
    }

    /// Marks `request` failed and returns whether it was current.
    pub fn hydration_failed(&self, request: Arc<HydrationRequest>) -> bool {
        self.hydration_failed_raw(&request.inner)
    }

    /// Applies one SSE event payload JSON string.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Decode`] or [`CoreError::Sync`].
    pub fn handle_event(&self, json: String) -> Result<SyncUpdate, CoreError> {
        let value: Value =
            serde_json::from_str(&json).map_err(|error| decode_error("event", &error))?;
        let update = lock(&self.inner).handle_event(value).map_err(core_error)?;
        Ok(SyncUpdate::new(update, &self.session_id))
    }

    /// Completes `request` with the session snapshot and oldest-first items JSON.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Decode`] or [`CoreError::Sync`].
    pub fn finish_hydration(
        &self,
        request: Arc<HydrationRequest>,
        session_json: String,
        items_json: String,
    ) -> Result<SyncUpdate, CoreError> {
        let session = SessionSnapshot::from_json(session_json.as_bytes())
            .map_err(|error| decode_error("session", &error))?;
        let items: Vec<ConversationItem> = decode_array(&items_json, "items", "item")?;
        let update = lock(&self.inner)
            .finish_hydration(&request.inner, &session, &items)
            .map_err(core_error)?;
        Ok(SyncUpdate::new(update, &self.session_id))
    }

    /// Starts a configuration read for `session_id`.
    pub fn begin_configuration_read(&self, session_id: String) -> Arc<ConfigurationRead> {
        Arc::new(ConfigurationRead {
            inner: lock(&self.inner).begin_configuration_read(&session_id),
        })
    }

    /// Finishes `read` with a session snapshot JSON string.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::ConfigurationRead`] or [`CoreError::Decode`].
    pub fn finish_configuration_read(
        &self,
        read: Arc<ConfigurationRead>,
        session_json: String,
    ) -> Result<SyncUpdate, CoreError> {
        let session = SessionSnapshot::from_json(session_json.as_bytes())
            .map_err(|error| decode_error("session", &error))?;
        let (_, update) = lock(&self.inner)
            .finish_configuration_read(&read.inner, &session)
            .map_err(core_error)?;
        Ok(SyncUpdate::new(update, &self.session_id))
    }

    /// Starts a session-list read.
    pub fn begin_list_read(&self) -> Arc<ListRead> {
        Arc::new(ListRead {
            inner: lock(&self.inner).begin_list_read(),
        })
    }

    /// Applies list rows from a finished list read.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Decode`] or [`CoreError::Sync`].
    pub fn finish_list_read(
        &self,
        read: Arc<ListRead>,
        rows_json: String,
    ) -> Result<SyncUpdate, CoreError> {
        let rows: Vec<SessionListItem> = decode_array(&rows_json, "session rows", "session row")?;
        let update = lock(&self.inner)
            .finish_list_read(&read.inner, &rows)
            .map_err(|error| core_error(core::SyncError::from(error)))?;
        Ok(SyncUpdate::new(update, &self.session_id))
    }

    /// Applies a `snapshot` or `changed` frame's rows JSON array.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Decode`] or [`CoreError::Sync`].
    pub fn handle_list_rows(&self, rows_json: String) -> Result<SyncUpdate, CoreError> {
        let rows: Vec<SessionListItem> = decode_array(&rows_json, "session rows", "session row")?;
        let update = lock(&self.inner)
            .handle_list_rows(&rows)
            .map_err(|error| core_error(core::SyncError::from(error)))?;
        Ok(SyncUpdate::new(update, &self.session_id))
    }

    /// Handles a `removed` frame and returns whether the watched session was removed.
    pub fn handle_removed(&self, ids: Vec<String>) -> bool {
        lock(&self.inner).handle_removed(&ids)
    }

    /// Returns whether a history read is in flight.
    pub fn is_hydrating(&self) -> bool {
        lock(&self.inner).is_hydrating()
    }

    /// Returns the published transcript rows.
    pub fn rows(&self) -> Vec<Row> {
        lock(&self.inner)
            .published()
            .map(|snapshot| map_vec(snapshot.rows.clone()))
            .unwrap_or_default()
    }

    /// Returns the published session header.
    pub fn header(&self) -> Option<SessionHeader> {
        lock(&self.inner).shown_header().map(Into::into)
    }

    /// Returns the published decision cards.
    pub fn decisions(&self) -> Vec<DecisionCard> {
        lock(&self.inner)
            .published()
            .map(|snapshot| {
                snapshot
                    .decisions
                    .iter()
                    .map(|decision| DecisionCard::from_reducer(decision, &self.session_id))
                    .collect()
            })
            .unwrap_or_default()
    }

    /// Returns the published event sections.
    pub fn sections(&self) -> Vec<EventSection> {
        lock(&self.inner)
            .reducer()
            .map(|live| live.sections().to_vec())
            .unwrap_or_default()
    }
}
