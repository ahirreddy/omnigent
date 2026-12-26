use std::collections::BTreeSet;

use serde_json::{Value, json};

use super::requests::{malformed_detail, session_path};
use super::{SessionError, lock};
use crate::http::HttpHeader;

pub(super) const SERVICE: &str = "omnigent.api.workspace.v1alpha1.WorkspaceService";

fns! {
    fn malformed(detail: impl Into<String>) -> SessionError => malformed_detail(detail);
}
client_methods! {
    pub(super) async fn workspace_capabilities(&self, session: &str, epoch: Option<u64>) -> BTreeSet<String> => {
        let epoch = epoch.unwrap_or_else(|| lock(&self.state).epoch);
        match self.workspace_unary_read_at_epoch(session, "GetCapabilities", &json!({}), epoch).await {
            Ok(v) => serde_json::from_value(v.get("capabilities").cloned().unwrap_or_else(|| json!([])))
                .map_err(|e| malformed(format!("GetCapabilities: {e}"))),
            Err(SessionError::HttpStatus { status: 404 | 501 }) => Ok(BTreeSet::new()),
            Err(error) => Err(error),
        }
    };
    pub(super) async fn workspace_unary_read_at_epoch(&self, session: &str, method: &str, body: &Value, epoch: u64) -> Value => {
        let path = session_path(session, &format!("/workspace/{SERVICE}/{method}"))?;
        let mut request = self.prepare("POST", &path, &[], Some(body))?;
        if request.epoch != epoch { return Err(SessionError::NotConnected); }
        request.request.headers.push(HttpHeader::new("Connect-Protocol-Version", "1"));
        let response = match self.read(request).await {
            Err(SessionError::HttpStatus { status: 503 }) => return Err(SessionError::HostOffline {
                message: "Can’t reach this session’s machine right now.".to_owned(),
            }),
            other => other?,
        };
        serde_json::from_slice(&response.body).map_err(|e| malformed(format!("{method}: {e}")))
    };
}
