//! The session list kept in display order (`omnigent_core::session_index`).
//!
//! The host hands over the rows that changed and gets back what the change altered, so a list of
//! hundreds does not cross the boundary for one row.

use std::sync::{Arc, Mutex};

use omnigent_core::session_index::SessionIndex as CoreIndex;
pub use omnigent_core::session_index::{SessionAttentionChange, SessionIndexChange};
use omnigent_core::sessions::SessionSummary as CoreSummary;

use crate::engine::lock;
use crate::sessions::{SessionFilter, SessionSummary};

/// The sessions a list holds, the ones matching its search and filter in display order (pinned
/// first, then most recently updated, then by id), and each one's attention.
#[derive(Debug, Default, uniffi::Object)]
pub struct SessionIndex {
    index: Mutex<CoreIndex>,
}

#[uniffi::export]
impl SessionIndex {
    /// An empty index showing every session that is not archived.
    #[must_use]
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    /// Replaces every session and the unread ids.
    pub fn reset(
        &self,
        sessions: Vec<SessionSummary>,
        unread_ids: Vec<String>,
    ) -> SessionIndexChange {
        let sessions = sessions.iter().map(CoreSummary::from).collect();
        lock(&self.index).reset(sessions, unread_ids.into_iter().collect())
    }

    /// Adds or replaces `upserted`, then drops the sessions of `removed`.
    pub fn update(
        &self,
        upserted: Vec<SessionSummary>,
        removed: Vec<String>,
    ) -> SessionIndexChange {
        let upserted = upserted.iter().map(CoreSummary::from).collect();
        lock(&self.index).update(upserted, &removed)
    }

    /// Replaces the unread ids. Read state changes attention, never the order.
    pub fn set_unread(&self, unread_ids: Vec<String>) -> SessionIndexChange {
        lock(&self.index).set_unread(unread_ids.into_iter().collect())
    }

    /// Searches for `text` among the sessions `filter` includes.
    pub fn set_query(&self, text: String, filter: SessionFilter) -> SessionIndexChange {
        lock(&self.index).set_query(&text, filter)
    }
}
