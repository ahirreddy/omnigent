//! A project's stored new-session defaults and icon, and the project order's sort mode.

use serde_json::{Map, Value, json};

use super::SessionError;
use super::json::Obj;
use super::projects::ProjectSummary;
use super::requests::{malformed, resource_path, uncertain, uncertain_ack};

pub const SANDBOX_HOST_CHOICE: &str = "__sandbox__";

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, serde::Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] #[serde(rename_all = "lowercase")]
    pub enum ProjectSortMode { Alphabetical, Manual }
}
client_records! {
    [Clone, Default, PartialEq, Eq, Hash] uniffi pub struct ProjectSettings {
        host_id: Option<String>, workspace: Option<String>, use_worktree: Option<bool>,
        base_branch: Option<String>, agent_id: Option<String>, model: Option<String>, effort: Option<String>,
    }
}
impl_fns! {
    ProjectSettings {
        pub fn from_config(config: Option<&Map<String, Value>>) -> Result<Self, String> => {
            let Some(obj) = config.map(Obj) else { return Ok(Self::default()); };
            decode_obj! { obj => Self {
                host_id: trimmed, workspace: trimmed, use_worktree: opt_bool, base_branch: trimmed,
                agent_id: trimmed, model: trimmed,
                effort = obj.get("effort").and_then(Value::as_str).filter(|v| !v.is_empty()).map(str::to_owned),
            }}
        };
        #[must_use] pub fn merged_into(&self, config: &Map<String, Value>, always_use_worktree: bool) -> Value => {
            let mut merged = config.clone();
            let trimmed = |v: &Option<String>| v.as_deref().map(str::trim).filter(|v| !v.is_empty()).map(str::to_owned);
            let host = trimmed(&self.host_id);
            let concrete_host = host.as_deref().is_some_and(|id| !id.starts_with(SANDBOX_HOST_CHOICE));
            let use_worktree = self.use_worktree.unwrap_or(always_use_worktree);
            let mut put = |k: &str, v: Option<Value>| match v { Some(v) => { merged.insert(k.to_owned(), v); } None => { merged.remove(k); } };
            put("host_id", host.map(Value::String));
            put("workspace", trimmed(&self.workspace).filter(|_| concrete_host).map(Value::String));
            put("use_worktree", (use_worktree != always_use_worktree).then_some(Value::Bool(use_worktree)));
            put("base_branch", trimmed(&self.base_branch).filter(|_| use_worktree).map(Value::String));
            put("agent_id", trimmed(&self.agent_id).map(Value::String));
            put("model", trimmed(&self.model).map(Value::String));
            put("effort", trimmed(&self.effort).map(Value::String));
            Value::Object(merged)
        };
    }
}
fns! {
    fn promoted_id(project: &ProjectSummary) -> Result<&str, SessionError> =>
        project.id.as_deref().ok_or_else(|| uncertain("the promoted project has no id"));
}
client_methods! {
    pub async fn project_settings(&self, project: &ProjectSummary) -> ProjectSettings => {
        let config = dispatch!(self, self.project_config(project).await)?;
        ProjectSettings::from_config(Some(&config)).map_err(malformed("project config"))
    };
    pub async fn save_project_settings(&self, project: &ProjectSummary, settings: &ProjectSettings, always_use_worktree: bool) -> ProjectSummary =>
        self.update_project_config(project, |c| settings.merged_into(c, always_use_worktree)).await;
    pub async fn set_project_muted(&self, project: &ProjectSummary, muted: bool) -> ProjectSummary =>
        self.set_project_config_key(project, "muted", muted.then_some(Value::Bool(true))).await;
    pub async fn set_project_icon(&self, project: &ProjectSummary, icon: Option<&str>) -> ProjectSummary =>
        self.set_project_config_key(project, "icon", icon.map(str::trim).filter(|i| !i.is_empty()).map(|i| Value::String(i.to_owned()))).await;
    async fn set_project_config_key(&self, project: &ProjectSummary, key: &str, value: Option<Value>) -> ProjectSummary =>
        self.update_project_config(project, |config| {
            let mut config = config.clone();
            match value { Some(v) => config.insert(key.to_owned(), v), None => config.remove(key) };
            Value::Object(config)
        }).await;
    pub async fn project_sort_mode(&self) -> ProjectSortMode => match dispatch!(self, self.get_json("/v1/projects/order", &[]).await) {
        Err(SessionError::HttpStatus { status: 404 }) => Ok(ProjectSortMode::Alphabetical),
        Ok(body) => Obj::of(&body, "/v1/projects/order").and_then(|o| o.str("sort_mode"))
            .map(|m| if m.as_deref() == Some("manual") { ProjectSortMode::Manual } else { ProjectSortMode::Alphabetical })
            .map_err(malformed("/v1/projects/order")),
        Err(error) => Err(error),
    };
    pub async fn sort_projects_alphabetically(&self) -> () =>
        self.write_json_empty("PUT", "/v1/projects/order", &json!({"ordered_project_ids": null})).await;
    async fn project_config(&self, project: &ProjectSummary) -> Map<String, Value> => {
        let Some(id) = &project.id else { return Ok(Map::new()); };
        let path = resource_path("/v1/projects", id, "")?;
        let body = self.get_json(&path, &[]).await?;
        Obj::of(&body, &path).and_then(|o| Ok(o.obj("config")?.map(|c| c.0.clone()).unwrap_or_default())).map_err(malformed(&path))
    };
    async fn update_project_config(&self, project: &ProjectSummary, update: impl FnOnce(&Map<String, Value>) -> Value) -> ProjectSummary => dispatched!(self, {
        let config = self.project_config(project).await?;
        let project = if project.id.is_some() { project.clone() } else { self.rename_project_rows(project, &project.name).await? };
        let path = format!("/v1/projects/{}", promoted_id(&project)?);
        let ack = self.write_json("PATCH", &path, &json!({"config": update(&config)})).await?;
        super::projects::project_from(&ack).map_err(uncertain_ack(&path))
    });
}

#[cfg(test)]
#[path = "project_settings_tests.rs"]
mod tests;
