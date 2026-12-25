use super::requests::{connected_base_url, validate_identifier};
use super::{SessionError, lock};
use crate::attachments::{
    AttachmentPreview, PreviewError, attachment_file_id, preview_from_response,
};
use crate::http::{HttpHeader, HttpResponse, TransportError};

client_methods! {
    pub dispatched attachment_preview(&self, session_id: &str, reference: &str) -> AttachmentPreview => {
        validate_identifier(session_id)?;
        let path = if let Some(path) = crate::attachments::preview::message_image_path(reference, session_id) {
            path
        } else {
            let file_id = self.attachment_file(session_id, reference)?;
            format!("/v1/sessions/{session_id}/resources/files/{file_id}/content")
        };
        preview_from_response(self.attachment_content(&path, None).await?).map_err(SessionError::Preview)
    };
    pub(super) async fn attachment_content(&self, path: &str, epoch: Option<u64>) -> HttpResponse => {
        let mut prepared = self.prepare("GET", path, &[], None)?;
        if epoch.is_some_and(|e| prepared.epoch != e) { return Err(SessionError::NotConnected); }
        prepared.request.headers.retain(|h| !h.name.eq_ignore_ascii_case("Accept"));
        prepared.request.headers.push(HttpHeader::new("Accept", "*/*"));
        let result = self.send_routed(prepared.request, prepared.addressing).await;
        let mut state = lock(&self.state);
        if state.epoch != prepared.epoch || !state.is_connected() { return Err(SessionError::NotConnected); }
        let response = result.map_err(|e| match e { TransportError::Cancelled => SessionError::Cancelled, other => SessionError::Transport(other) })?;
        if response.status == 401 { state.authentication_failed(); }
        Ok(response)
    };
    fn attachment_file(&self, session_id: &str, reference: &str) -> Result<String, SessionError> => {
        let state = lock(&self.state);
        let endpoint = state.connection.as_ref().filter(|c| c.is_connected()).ok_or(SessionError::NotConnected)?.endpoint();
        let base = connected_base_url(endpoint.base_url())?;
        attachment_file_id(&base, endpoint.databricks_org_id(), Some(reference), session_id)
            .ok_or(SessionError::Preview(PreviewError::NotASessionFile))
    };
}
