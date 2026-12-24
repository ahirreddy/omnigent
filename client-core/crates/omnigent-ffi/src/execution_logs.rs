//! Execution logs: a session's items as raw JSON, oldest first.

pub use omnigent_core::execution_logs::{
    RawItem as RawSessionItem, RawItemsPage as RawSessionItemsPage,
};
pub use omnigent_core::stream_log::StreamLogEntry as StreamLogEvent;

use crate::client::ClientCore;
use crate::errors::CoreError;

#[uniffi::export]
impl ClientCore {
    /// A page of `session_id`'s items as raw JSON, oldest first, starting after `after`.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors and `MalformedResponse`.
    pub async fn raw_session_items(
        &self,
        session_id: String,
        after: Option<String>,
    ) -> Result<RawSessionItemsPage, CoreError> {
        self.sessions()
            .raw_session_items(&session_id, after.as_deref())
            .await
            .map_err(CoreError::from)
    }

    /// The events kept from `session_id`'s open stream, oldest first: the last 500 since it was
    /// opened, those after the `after` index only. Empty for a session whose stream isn't open.
    #[must_use]
    pub fn session_stream_log(
        &self,
        session_id: String,
        after: Option<u64>,
    ) -> Vec<StreamLogEvent> {
        self.sessions().stream_log(&session_id, after)
    }
}
