use serde_json::{Value, json};

use super::requests::{malformed, refused_write, validate_identifier};
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;
use crate::slash::{SkillCatalog, SlashOptions};

impl<T: HttpTransport> ClientCore<T> {
    /// The skills `session_id`'s host offers it, for the composer's `/` menu.
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; the read errors (409 while the session's host is not ready, 503 while it is offline); [`SessionError::MalformedResponse`].
    pub async fn session_skills(&self, session_id: &str) -> Result<SkillCatalog, SessionError> {
        validate_identifier(session_id)?;
        self.get_decoded(
            "/v1/skills",
            &[("session_id", session_id.to_owned())],
            SkillCatalog::from_value,
        )
        .await
    }

    /// The skills `harness` would see in `path` on `host_id` (`GET /v1/skills?host_id=`), for the new-session composer before a session exists.
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; the read errors (503 while the host is offline); [`SessionError::MalformedResponse`].
    pub async fn host_skills(
        &self,
        host_id: &str,
        harness: &str,
        path: &str,
        agent_id: Option<&str>,
    ) -> Result<SkillCatalog, SessionError> {
        validate_identifier(host_id)?;
        let mut query = vec![
            ("host_id", host_id.to_owned()),
            ("harness", harness.to_owned()),
            ("path", path.to_owned()),
        ];
        if let Some(agent_id) = agent_id.filter(|id| !id.is_empty()) {
            query.push(("agent_id", agent_id.to_owned()));
        }
        self.get_decoded("/v1/skills", &query, SkillCatalog::from_value)
            .await
    }

    /// Which server-backed commands the composer may offer (`GET /v1/info`).
    ///
    /// # Errors
    /// The read errors and [`SessionError::MalformedResponse`].
    pub async fn slash_options(&self) -> Result<SlashOptions, SessionError> {
        let value = self.server_info(super::requests::InfoReadMode::Share).await;
        if let Ok(info) = &value {
            self.record_attachment_policy(info);
        }
        self.dispatch();
        SlashOptions::from_info(value?.as_ref()).map_err(malformed("/v1/info"))
    }

    /// Runs `/clear` (`clear` event).
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; [`SessionError::ReadOnly`] when the cached row is below edit permission or the server answers `403`; [`SessionError::SessionNotFound`] for its `404`; the write errors.
    pub async fn clear_context(&self, session_id: &str) -> Result<Option<String>, SessionError> {
        dispatched!(self, {
            self.cached_editable(session_id)?;
            let path = format!("/v1/sessions/{session_id}/events");
            let body = json!({"type": "clear", "data": {}});
            let response = self
                .write(self.prepare("POST", &path, &[], Some(&body))?)
                .await
                .map_err(refused_write(session_id))?;
            lock(&self.state).request_rehydration(session_id);
            Ok(successor_session(&response.body, session_id))
        })
    }
}

fn successor_session(body: &[u8], session_id: &str) -> Option<String> {
    let acknowledgement: Value = serde_json::from_slice(body).ok()?;
    acknowledgement
        .get("session_id")
        .and_then(Value::as_str)
        .filter(|id| !id.is_empty() && *id != session_id)
        .map(str::to_owned)
}
