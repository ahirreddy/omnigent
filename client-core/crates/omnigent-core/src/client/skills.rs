use serde_json::Value;

use super::requests::{malformed, validate_identifier};
use crate::slash::{SkillCatalog, SlashOptions};

fns! {
    fn successor_session(body: &[u8], session_id: &str) -> Option<String> =>
        serde_json::from_slice::<Value>(body).ok()?
            .get("session_id").and_then(Value::as_str).filter(|id| !id.is_empty() && *id != session_id).map(str::to_owned);
}

client_methods! {
    pub async fn session_skills(&self, session_id: &str) -> SkillCatalog => {
        validate_identifier(session_id)?;
        self.get_decoded("/v1/skills", &[("session_id", session_id.to_owned())], SkillCatalog::from_value).await
    };
    pub async fn host_skills(&self, host_id: &str, harness: &str, path: &str, agent_id: Option<&str>) -> SkillCatalog => {
        validate_identifier(host_id)?;
        let mut query = vec![("host_id", host_id.to_owned()), ("harness", harness.to_owned()), ("path", path.to_owned())];
        if let Some(id) = agent_id.filter(|id| !id.is_empty()) { query.push(("agent_id", id.to_owned())); }
        self.get_decoded("/v1/skills", &query, SkillCatalog::from_value).await
    };
    pub async fn slash_options(&self) -> SlashOptions => {
        let value = dispatch!(self, {
            let info = self.server_info(super::requests::InfoReadMode::Share).await;
            if let Ok(info) = &info { self.record_attachment_policy(info); }
            info
        })?;
        SlashOptions::from_info(value.as_ref()).map_err(malformed("/v1/info"))
    };
    pub async fn clear_context(&self, session_id: &str) -> Option<String> =>
        Ok(successor_session(&dispatch!(self, self.post_session_event(session_id, "clear").await)?.body, session_id));
}
