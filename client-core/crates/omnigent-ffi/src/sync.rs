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
use crate::macros::{debug_name, export_impl, ffi_records, map_struct, map_vec};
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

export_impl!(HydrationRequest {
    /// The session to read.
    fn session_id() -> String => |this| this.inner.session_id.clone();
});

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

    pub(crate) fn with<R>(&self, f: impl FnOnce(&mut core::ConversationSync) -> R) -> R {
        f(&mut lock(&self.inner))
    }

    pub(crate) fn applied(&self, update: core::SyncUpdate) -> Applied {
        Applied::new(update, &self.session_id)
    }

    pub(crate) fn apply(
        &self,
        f: impl FnOnce(&mut core::ConversationSync) -> core::SyncUpdate,
    ) -> Applied {
        self.applied(self.with(f))
    }

    pub(crate) fn try_apply<E: Into<core::SyncError>>(
        &self,
        f: impl FnOnce(&mut core::ConversationSync) -> Result<core::SyncUpdate, E>,
    ) -> Result<Applied, CoreError> {
        let update = self.with(f).map_err(|e| core_error(e.into()))?;
        Ok(self.applied(update))
    }
}

export_impl!(ConversationSync {
    /// Starts watching `session_id`.
    new fn new(session_id: String) -> Arc<Self> => Self::create(&session_id);
    /// Returns the watched session id.
    fn session_id() -> String => |this| this.session_id.clone();
    /// Opens a fresh reducer and returns a hydration request token.
    fn open_stream() -> Arc<HydrationRequest> => |this|
        Arc::new(HydrationRequest { inner: this.with(core::ConversationSync::open_stream) });
    /// Ends the stream and abandons any in-flight hydration.
    fn close_stream() -> () => |this| this.with(core::ConversationSync::close_stream);
    /// Stops watching this conversation.
    fn stop() -> () => |this| this.with(core::ConversationSync::stop);
    /// Requests a history read if none is currently in flight.
    fn request_hydration() -> Option<Arc<HydrationRequest>> => |this|
        this.with(core::ConversationSync::request_hydration).map(|inner| Arc::new(HydrationRequest { inner }));
    /// Marks `request` failed and returns whether it was current.
    fn hydration_failed(request: Arc<HydrationRequest>) -> bool => |this|
        this.with(|s| s.hydration_failed(&request.inner));
    /// Applies one SSE event payload JSON string.
    fn handle_event(json: String) -> Result<SyncUpdate, CoreError> => |this| {
        let value: Value = serde_json::from_str(&json).map_err(|e| decode_error("event", &e))?;
        let update = this.with(|s| s.handle_event(value)).map_err(core_error)?;
        Ok(SyncUpdate::new(update, &this.session_id))
    };
    /// Completes `request` with the session snapshot and oldest-first items JSON.
    fn finish_hydration(request: Arc<HydrationRequest>, session_json: String, items_json: String) -> Result<SyncUpdate, CoreError> => |this| {
        let session = SessionSnapshot::from_json(session_json.as_bytes()).map_err(|e| decode_error("session", &e))?;
        let items: Vec<ConversationItem> = decode_array(&items_json, "items", "item")?;
        let update = this.with(|s| s.finish_hydration(&request.inner, &session, &items)).map_err(core_error)?;
        Ok(SyncUpdate::new(update, &this.session_id))
    };
    /// Starts a configuration read for `session_id`.
    fn begin_configuration_read(session_id: String) -> Arc<ConfigurationRead> => |this|
        Arc::new(ConfigurationRead { inner: this.with(|s| s.begin_configuration_read(&session_id)) });
    /// Finishes `read` with a session snapshot JSON string.
    fn finish_configuration_read(read: Arc<ConfigurationRead>, session_json: String) -> Result<SyncUpdate, CoreError> => |this| {
        let session = SessionSnapshot::from_json(session_json.as_bytes()).map_err(|e| decode_error("session", &e))?;
        let (_, update) = this.with(|s| s.finish_configuration_read(&read.inner, &session)).map_err(core_error)?;
        Ok(SyncUpdate::new(update, &this.session_id))
    };
    /// Starts a session-list read.
    fn begin_list_read() -> Arc<ListRead> => |this|
        Arc::new(ListRead { inner: this.with(|s| s.begin_list_read()) });
    /// Applies list rows from a finished list read.
    fn finish_list_read(read: Arc<ListRead>, rows_json: String) -> Result<SyncUpdate, CoreError> => |this| {
        let rows: Vec<SessionListItem> = decode_array(&rows_json, "session rows", "session row")?;
        let update = this.with(|s| s.finish_list_read(&read.inner, &rows)).map_err(|e| core_error(core::SyncError::from(e)))?;
        Ok(SyncUpdate::new(update, &this.session_id))
    };
    /// Applies a `snapshot` or `changed` frame's rows JSON array.
    fn handle_list_rows(rows_json: String) -> Result<SyncUpdate, CoreError> => |this| {
        let rows: Vec<SessionListItem> = decode_array(&rows_json, "session rows", "session row")?;
        let update = this.with(|s| s.handle_list_rows(&rows)).map_err(|e| core_error(core::SyncError::from(e)))?;
        Ok(SyncUpdate::new(update, &this.session_id))
    };
    /// Handles a `removed` frame and returns whether the watched session was removed.
    fn handle_removed(ids: Vec<String>) -> bool => |this| this.with(|s| s.handle_removed(&ids));
    /// Returns whether a history read is in flight.
    fn is_hydrating() -> bool => |this| this.with(|s| s.is_hydrating());
    /// Returns the published transcript rows.
    fn rows() -> Vec<Row> => |this|
        this.with(|s| s.published().map(|p| map_vec(p.rows.clone()))).unwrap_or_default();
    /// Returns the published session header.
    fn header() -> Option<SessionHeader> => |this| this.with(|s| s.shown_header()).map(Into::into);
    /// Returns the published decision cards.
    fn decisions() -> Vec<DecisionCard> => |this| this
        .with(|s| s.published().map(|p| p.decisions.iter().map(|d| DecisionCard::from_reducer(d, &this.session_id)).collect()))
        .unwrap_or_default();
    /// Returns the published event sections.
    fn sections() -> Vec<EventSection> => |this|
        this.with(|s| s.reducer().map(|live| live.sections().to_vec())).unwrap_or_default();
});
