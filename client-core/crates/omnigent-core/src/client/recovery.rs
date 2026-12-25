use serde_json::{Value, json};

use super::json::{as_object, opt_bool};
use super::requests::{refused_write, uncertain_ack};
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;
use crate::recovery::{CONTINUE_PROMPT, FailureRecovery};

impl<T: HttpTransport> ClientCore<T> {
    /// Recovers `session_id`'s failed turn as `recovery` says.
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`]; [`SessionError::ReadOnly`] from the cached row or the server's `403`; [`SessionError::SessionNotFound`] for its `404`; [`SessionError::MessageDenied`] when a policy blocks the continuation; the write errors; and [`SessionError::DeliveryUncertain`] for an unreadable acknowledgement.
    pub async fn recover_turn(
        &self,
        session_id: &str,
        recovery: FailureRecovery,
    ) -> Result<bool, SessionError> {
        dispatched!(self, {
            self.cached_editable(session_id)?;
            let path = format!("/v1/sessions/{session_id}/events");
            let body = match recovery {
                FailureRecovery::Continue => json!({"type": "message", "data": {"role": "user",
                    "content": [{"type": "input_text", "text": CONTINUE_PROMPT}]}}),
                FailureRecovery::Resume => json!({"type": "retry_session", "data": {}}),
            };
            let value = self
                .write_json("POST", &path, &body)
                .await
                .map_err(refused_write(session_id))?;
            let recovered = acknowledged(&value, recovery).map_err(uncertain_ack(&path))?;
            lock(&self.state).request_rehydration(session_id);
            recovered
        })
    }
}

fn acknowledged(
    value: &Value,
    recovery: FailureRecovery,
) -> Result<Result<bool, SessionError>, String> {
    let object = as_object(value, "acknowledgement")?;
    if opt_bool(object, "denied")? == Some(true) {
        return Ok(Err(SessionError::MessageDenied {
            reason: super::json::opt_str(object, "reason")?,
        }));
    }
    Ok(Ok(match recovery {
        FailureRecovery::Continue => opt_bool(object, "queued")?.ok_or("`queued` is missing")?,
        FailureRecovery::Resume => {
            opt_bool(object, "recovered")?.ok_or("`recovered` is missing")?
        }
    }))
}
