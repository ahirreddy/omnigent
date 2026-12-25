use serde_json::{Value, json};

use super::json::Obj;
use super::requests::{
    acknowledgement, error_code, refused_write, rejected, rejection_message, uncertain,
    uncertain_ack,
};
use super::{SessionError, lock};
use crate::creation::CreationHost;
use crate::sandbox_state::{SandboxOperation, SandboxOperationOutcome};

#[derive(Debug, Clone, Copy)]
pub(super) enum SandboxUse<'a> {
    Chrome,
    Runtime(&'a str),
}

fns! {
    pub(super) fn managed_sandbox(host: &CreationHost, provider: &str) -> bool =>
        !provider.is_empty()
            && host.sandbox_provider.as_deref() == Some(provider)
            && host.name.strip_prefix("omnigent-").and_then(|n| n.strip_prefix(provider)).and_then(|s| s.strip_prefix('-'))
                .is_some_and(|num| (1..=20).contains(&num.len()) && num.bytes().all(|b| b.is_ascii_digit()));
}

client_methods! {
    pub async fn sandbox_runtime_host(&self, session_id: &str, account_id: &str, expected_host_id: &str, provider: &str) -> Option<String> =>
        self.owned_sandbox_host(session_id, account_id, provider, SandboxUse::Runtime(expected_host_id)).await;
    pub(super) async fn owned_sandbox_host(&self, session_id: &str, account_id: &str, provider: &str, purpose: SandboxUse<'_>) -> Option<String> => {
        let epoch = self.paired_workspace_generation(account_id)?;
        if !lock(&self.state).routes_by_host() { return Ok(None); }
        let session = dispatch!(self, self.browser_session(session_id).await)?;
        if !self.is_current_epoch(epoch) { return Err(SessionError::NotConnected); }
        let str_f = |k| session.get(k).and_then(Value::as_str);
        let bool_f = |k| session.get(k).and_then(Value::as_bool);
        if str_f("id") != Some(session_id)
            || session.get("permission_level").and_then(Value::as_i64) != Some(crate::terminal::OWNER_LEVEL)
            || (matches!(purpose, SandboxUse::Chrome) && bool_f("host_online") == Some(false))
        { return Ok(None); }
        let Some(host_id) = str_f("host_id") else { return Ok(None); };
        if let SandboxUse::Runtime(expected) = purpose
            && (host_id != expected || bool_f("archived") == Some(true) || bool_f("read_only") == Some(true)
                || session.get("parent_session_id").is_some_and(|id| !id.is_null()))
        { return Ok(None); }
        let hosts = self.hosts().await?;
        if !self.is_current_epoch(epoch) { return Err(SessionError::NotConnected); }
        Ok(hosts.into_iter().find(|h| {
            h.host_id == host_id && managed_sandbox(h, provider)
                && (h.status == "online" || (matches!(purpose, SandboxUse::Runtime(_)) && h.status == "offline"))
        }).map(|h| h.name))
    };
    pub async fn sandbox_operation(&self, session_id: &str, operation: SandboxOperation) -> SandboxOperationOutcome => dispatched!(self, {
        self.cached_editable(session_id)?;
        let path = format!("/v1/sessions/{session_id}/events");
        let event = match operation { SandboxOperation::Wake => "retry_session", SandboxOperation::Stop => "stop_session" };
        let body = json!({"type": event, "data": {}});
        // 503 carries a server reason when the runner could not be reached.
        let prepared = self.prepare("POST", &path, &[], Some(&body))?;
        let response = self.write_allowing(prepared, Some(503)).await.map_err(refused_write(session_id))?;
        lock(&self.state).request_rehydration(session_id);
        if response.status == 503 {
            return Err(if error_code(&response.body).is_some() { rejected(503, rejection_message(&response.body, 503)) }
                else { uncertain(format!("{path} answered HTTP 503")) });
        }
        if operation == SandboxOperation::Stop { return Ok(SandboxOperationOutcome::Stopped); }
        let value = acknowledgement(&path, &response)?;
        let recovered = Obj::of(&value, "acknowledgement")
            .and_then(|o| o.opt_bool("recovered")?.ok_or_else(|| "`recovered` is missing".to_owned()))
            .map_err(uncertain_ack(&path))?;
        Ok(if recovered { SandboxOperationOutcome::Started } else { SandboxOperationOutcome::AlreadyRunning })
    });
}
