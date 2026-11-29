//! Platform uploads with per-request byte progress and cancellation.

use std::sync::Arc;

use omnigent_core::attachments::UploadAttempt;

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::http::{HttpRequest, HttpResponse, TransportError};
use crate::runtime::Sessions;

/// One platform request, owned by the composer for cancellation.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait AttachmentTransport: Send + Sync {
    /// Sends the multipart body and reports its byte progress.
    async fn send_upload(
        &self,
        request: HttpRequest,
        progress: Arc<AttachmentProgress>,
    ) -> Result<HttpResponse, TransportError>;
}

/// Progress sink scoped to one attempt at uploading one attachment.
#[derive(Debug, uniffi::Object)]
pub struct AttachmentProgress {
    sessions: Arc<Sessions>,
    attempt: UploadAttempt,
}

#[uniffi::export]
impl AttachmentProgress {
    /// Records a fraction between zero and one. Late callbacks from older attempts are ignored.
    pub fn report(&self, fraction: f64) -> bool {
        self.sessions
            .report_attachment_progress(&self.attempt, fraction)
    }
}

#[uniffi::export]
impl ClientCore {
    /// Uploads a staged file through a platform-owned transfer. First messages may upload
    /// before the session stream is ready.
    ///
    /// # Errors
    ///
    /// The same draft and session errors as [`Self::upload_attachment`].
    pub async fn transfer_attachment(
        &self,
        session_id: String,
        item_id: u64,
        first_message: bool,
        transport: Arc<dyn AttachmentTransport>,
    ) -> Result<(), CoreError> {
        let item = self.inner.draft_item(&session_id, item_id)?;
        let boundary = self.inner.upload_boundary(item_id)?;
        let sessions = &self.inner.sessions;
        sessions
            .upload_attachment_using(
                &session_id,
                item,
                &boundary,
                !first_message,
                |request, attempt| {
                    let progress = Arc::new(AttachmentProgress {
                        sessions: Arc::clone(sessions),
                        attempt,
                    });
                    async move {
                        transport
                            .send_upload(request.into(), progress)
                            .await
                            .map(Into::into)
                            .map_err(Into::into)
                    }
                },
            )
            .await
            .map(|_| ())
            .map_err(CoreError::from)
    }
}
