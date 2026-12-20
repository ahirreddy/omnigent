//! Owner checks for local runtime controls, and the server's wake and stop operations.

use serde_json::{Value, json};

use super::json::{as_object, opt_bool};
use super::requests::{acknowledgement, error_code, refused_write, rejection_message};
use super::{ClientCore, SessionError, lock};
use crate::creation::CreationHost;
use crate::http::HttpTransport;
use crate::sandbox_state::{SandboxOperation, SandboxOperationOutcome};

/// Match the trusted local CLI's provider and a server-generated numeric machine name.
pub(super) fn managed_sandbox(host: &CreationHost, provider: &str) -> bool {
    !provider.is_empty()
        && host.sandbox_provider.as_deref() == Some(provider)
        && host
            .name
            .strip_prefix("omnigent-")
            .and_then(|name| name.strip_prefix(provider))
            .and_then(|suffix| suffix.strip_prefix('-'))
            .is_some_and(|number| {
                (1..=20).contains(&number.len()) && number.bytes().all(|byte| byte.is_ascii_digit())
            })
}

#[derive(Debug, Clone, Copy)]
pub(super) enum SandboxUse<'a> {
    Chrome,
    Runtime(&'a str),
}

impl<T: HttpTransport> ClientCore<T> {
    /// Recheck the owner and the exact managed host before a local runtime operation.
    /// A stopped machine can change compute size, even though it cannot run Chrome.
    ///
    /// # Errors
    ///
    /// The account changed, or reading the session or host failed.
    #[allow(
        clippy::future_not_send,
        reason = "The host transport need not be Send on WASM"
    )]
    pub async fn sandbox_runtime_host(
        &self,
        session_id: &str,
        account_id: &str,
        expected_host_id: &str,
        provider: &str,
    ) -> Result<Option<String>, SessionError> {
        self.owned_sandbox_host(
            session_id,
            account_id,
            provider,
            SandboxUse::Runtime(expected_host_id),
        )
        .await
    }

    #[allow(
        clippy::future_not_send,
        reason = "The host transport need not be Send on WASM"
    )]
    pub(super) async fn owned_sandbox_host(
        &self,
        session_id: &str,
        account_id: &str,
        provider: &str,
        purpose: SandboxUse<'_>,
    ) -> Result<Option<String>, SessionError> {
        let epoch = self.paired_workspace_generation(account_id)?;
        if !lock(&self.state).routes_by_host() {
            return Ok(None);
        }
        let result = self.browser_session(session_id).await;
        self.dispatch();
        let session = result?;
        if !self.is_current_epoch(epoch) {
            return Err(SessionError::NotConnected);
        }
        if session.get("id").and_then(Value::as_str) != Some(session_id)
            || session.get("permission_level").and_then(Value::as_i64)
                != Some(crate::terminal::OWNER_LEVEL)
            || (matches!(purpose, SandboxUse::Chrome)
                && session.get("host_online").and_then(Value::as_bool) == Some(false))
        {
            return Ok(None);
        }
        let Some(host_id) = session.get("host_id").and_then(Value::as_str) else {
            return Ok(None);
        };
        if let SandboxUse::Runtime(expected) = purpose
            && (host_id != expected
                || session.get("archived").and_then(Value::as_bool) == Some(true)
                || session.get("read_only").and_then(Value::as_bool) == Some(true)
                || session
                    .get("parent_session_id")
                    .is_some_and(|id| !id.is_null()))
        {
            return Ok(None);
        }
        let hosts = self.hosts().await?;
        if !self.is_current_epoch(epoch) {
            return Err(SessionError::NotConnected);
        }
        Ok(hosts
            .into_iter()
            .find(|host| {
                host.host_id == host_id
                    && managed_sandbox(host, provider)
                    && (host.status == "online"
                        || (matches!(purpose, SandboxUse::Runtime(_)) && host.status == "offline"))
            })
            .map(|host| host.name))
    }

    /// Asks the server for `operation` on `session_id` with one event: `retry_session` wakes the
    /// sandbox (or relaunches it) and starts its agent, `stop_session` ends the agent's process.
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`] before any request; [`SessionError::ReadOnly`] from
    /// the cached row or the server's `403`; [`SessionError::SessionNotFound`] for its `404`;
    /// [`SessionError::Rejected`] with the server's reason when it refused, also for a `503`
    /// that carries one (the runner could not be brought back or reached); the write errors;
    /// and [`SessionError::DeliveryUncertain`] for any other `503` or an unreadable answer.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn sandbox_operation(
        &self,
        session_id: &str,
        operation: SandboxOperation,
    ) -> Result<SandboxOperationOutcome, SessionError> {
        let result = self.post_sandbox_operation(session_id, operation).await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn post_sandbox_operation(
        &self,
        session_id: &str,
        operation: SandboxOperation,
    ) -> Result<SandboxOperationOutcome, SessionError> {
        self.cached_editable(session_id)?;
        let path = format!("/v1/sessions/{session_id}/events");
        let event = match operation {
            SandboxOperation::Wake => "retry_session",
            SandboxOperation::Stop => "stop_session",
        };
        let body = json!({"type": event, "data": {}});
        // The server answers both events with `503` and its reason when the runner could not be
        // brought back or reached; that answer is read here instead of passing for a lost write.
        let prepared = self.prepare("POST", &path, &[], Some(&body))?;
        let response = self
            .write_allowing(prepared, Some(503))
            .await
            .map_err(refused_write(session_id))?;
        lock(&self.state).request_rehydration(session_id);
        if response.status == 503 {
            return Err(if error_code(&response.body).is_some() {
                SessionError::Rejected {
                    status: 503,
                    message: rejection_message(&response.body, 503),
                }
            } else {
                SessionError::DeliveryUncertain {
                    detail: format!("{path} answered HTTP 503"),
                }
            });
        }
        if operation == SandboxOperation::Stop {
            return Ok(SandboxOperationOutcome::Stopped);
        }
        let value = acknowledgement(&path, &response)?;
        let recovered = as_object(&value, "acknowledgement")
            .and_then(|object| opt_bool(object, "recovered"))
            .and_then(|recovered| recovered.ok_or_else(|| "`recovered` is missing".to_owned()))
            .map_err(|detail| SessionError::DeliveryUncertain {
                detail: format!("unreadable {path} acknowledgement: {detail}"),
            })?;
        Ok(if recovered {
            SandboxOperationOutcome::Started
        } else {
            SandboxOperationOutcome::AlreadyRunning
        })
    }
}
