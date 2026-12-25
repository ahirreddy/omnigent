use super::events::{
    MessageSubmission, SendPayload, upload_failure, upload_outlived_connection, upload_request,
};
use super::requests::validate_identifier;
use super::{ClientCore, SessionError, lock};
use crate::attachments::{UploadError, UploadFile, UploadedAttachment};
use crate::http::HttpTransport;

impl<T: HttpTransport> ClientCore<T> {
    /// Sends `text` with `files` to `session_id` from outside its composer: each file uploads to the session, then the message posts.
    ///
    /// # Errors
    /// [`SessionError::EmptyMessage`] and [`SessionError::InvalidIdentifier`] before any request; the cached-row errors; an upload's errors as [`Self::upload_attachment`]'s; then the message's as [`Self::send_message`]'s, of which [`SessionError::HostOffline`] and [`SessionError::MessageDenied`] were refused and only [`SessionError::DeliveryUncertain`] may have delivered.
    pub async fn send_external_message(
        &self,
        session_id: &str,
        text: &str,
        files: &[UploadFile],
        boundary: &str,
    ) -> Result<MessageSubmission, SessionError> {
        dispatched!(self, {
            validate_identifier(session_id)?;
            if text.trim().is_empty() && files.is_empty() {
                return Err(SessionError::EmptyMessage);
            }
            self.require_sendable(session_id, false)?;
            let mut uploaded = Vec::with_capacity(files.len());
            for file in files {
                uploaded.push(self.upload_external(session_id, file, boundary).await?);
            }
            let (target, local) = Self::upload_target(&lock(&self.state), session_id)?;
            target.validate_message_attachments(&uploaded, local)?;
            self.post_message(
                session_id,
                text,
                &SendPayload::Message,
                &uploaded,
                false,
                None,
            )
            .await
        })
    }

    async fn upload_external(
        &self,
        session_id: &str,
        file: &UploadFile,
        boundary: &str,
    ) -> Result<UploadedAttachment, SessionError> {
        let (target, request, epoch) = {
            let state = self.upload_state(session_id).await?;
            let (target, _) = Self::upload_target(&state, session_id)?;
            let request = upload_request(&state, &target, file, boundary)?;
            (target, request, state.epoch)
        };
        let result = self.transport.send(request).await;
        let mut state = lock(&self.state);
        let mapped = if state.epoch == epoch {
            target.response(file, result)
        } else {
            Err(upload_outlived_connection())
        };
        if mapped == Err(UploadError::Unauthorized) {
            state.authentication_failed();
        }
        mapped.map_err(|error| upload_failure(session_id, error))
    }
}
