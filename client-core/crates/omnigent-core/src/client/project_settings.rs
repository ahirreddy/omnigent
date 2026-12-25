//! A project's stored new-session defaults and icon, and the project order's sort mode.

use serde_json::{Map, Value, json};

use super::json::Obj;
use super::projects::ProjectSummary;
use super::requests::{malformed, resource_path, uncertain, uncertain_ack};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

/// The host choice that provisions a managed sandbox (the web's `SANDBOX_HOST_CHOICE`).
pub const SANDBOX_HOST_CHOICE: &str = "__sandbox__";

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ProjectSettings => "A project's new-session defaults." {
        pub host_id: Option<String>, pub workspace: Option<String>, pub use_worktree: Option<bool>,
        pub base_branch: Option<String>, pub agent_id: Option<String>,
        pub model: Option<String>, pub effort: Option<String>,
    }
}

impl ProjectSettings {
    /// Reads the settings from a project's `config` object; a missing one has none.
    pub fn from_config(config: Option<&Map<String, Value>>) -> Result<Self, String> {
        let Some(obj) = config.map(Obj) else {
            return Ok(Self::default());
        };
        // The server stores config untyped, so a malformed effort is no default.
        decode_obj! { obj => Self {
            host_id: trimmed, workspace: trimmed, use_worktree: opt_bool, base_branch: trimmed,
            agent_id: trimmed, model: trimmed,
            effort = obj.get("effort").and_then(Value::as_str).filter(|v| !v.is_empty()).map(str::to_owned),
        }}
    }

    /// `config` with this form's keys replaced, as the web's Project settings saves them: a folder only with a concrete host, the worktree choice only when it differs from the global default `always_use_worktree`, and a base branch only with a worktree.
    #[must_use]
    pub fn merged_into(&self, config: &Map<String, Value>, always_use_worktree: bool) -> Value {
        let mut merged = config.clone();
        let trimmed = |value: &Option<String>| {
            value
                .as_deref()
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .map(str::to_owned)
        };
        let host = trimmed(&self.host_id);
        let concrete_host = host
            .as_deref()
            .is_some_and(|id| !id.starts_with(SANDBOX_HOST_CHOICE));
        let use_worktree = self.use_worktree.unwrap_or(always_use_worktree);
        let mut put = |key: &str, value: Option<Value>| match value {
            Some(value) => {
                merged.insert(key.to_owned(), value);
            }
            None => {
                merged.remove(key);
            }
        };
        put("host_id", host.map(Value::String));
        put(
            "workspace",
            trimmed(&self.workspace)
                .filter(|_| concrete_host)
                .map(Value::String),
        );
        put(
            "use_worktree",
            (use_worktree != always_use_worktree).then_some(Value::Bool(use_worktree)),
        );
        put(
            "base_branch",
            trimmed(&self.base_branch)
                .filter(|_| use_worktree)
                .map(Value::String),
        );
        put("agent_id", trimmed(&self.agent_id).map(Value::String));
        put("model", trimmed(&self.model).map(Value::String));
        put("effort", trimmed(&self.effort).map(Value::String));
        Value::Object(merged)
    }
}

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, serde::Deserialize)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] #[serde(rename_all = "lowercase")] pub enum ProjectSortMode => "How the sidebar orders projects." {
        Alphabetical, Manual,
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// The stored defaults of `project`; a label-only project has none yet.
    pub async fn project_settings(
        &self,
        project: &ProjectSummary,
    ) -> Result<ProjectSettings, SessionError> {
        let config = dispatch!(self, self.project_config(project).await)?;
        ProjectSettings::from_config(Some(&config)).map_err(malformed("project config"))
    }

    /// Saves `settings` as `project`'s defaults, promoting a label-only project first, and returns the project with its id.
    pub async fn save_project_settings(
        &self,
        project: &ProjectSummary,
        settings: &ProjectSettings,
        always_use_worktree: bool,
    ) -> Result<ProjectSummary, SessionError> {
        self.update_project_config(project, |config| {
            settings.merged_into(config, always_use_worktree)
        })
        .await
    }

    /// Saves the viewer's project mute alongside its existing config.
    pub async fn set_project_muted(
        &self,
        project: &ProjectSummary,
        muted: bool,
    ) -> Result<ProjectSummary, SessionError> {
        self.set_project_config_key(project, "muted", muted.then_some(Value::Bool(true)))
            .await
    }

    /// Sets or clears `project`'s emoji icon (`config.icon`), promoting a label-only project.
    pub async fn set_project_icon(
        &self,
        project: &ProjectSummary,
        icon: Option<&str>,
    ) -> Result<ProjectSummary, SessionError> {
        let value = icon
            .map(str::trim)
            .filter(|icon| !icon.is_empty())
            .map(|icon| Value::String(icon.to_owned()));
        self.set_project_config_key(project, "icon", value).await
    }

    async fn set_project_config_key(
        &self,
        project: &ProjectSummary,
        key: &str,
        value: Option<Value>,
    ) -> Result<ProjectSummary, SessionError> {
        self.update_project_config(project, |config| {
            let mut config = config.clone();
            match value {
                Some(value) => config.insert(key.to_owned(), value),
                None => config.remove(key),
            };
            Value::Object(config)
        })
        .await
    }

    /// How projects are sorted (`GET /v1/projects/order`); a server without an order sorts them by name.
    pub async fn project_sort_mode(&self) -> Result<ProjectSortMode, SessionError> {
        match dispatch!(self, self.get_json("/v1/projects/order", &[]).await) {
            Err(SessionError::HttpStatus { status: 404 }) => Ok(ProjectSortMode::Alphabetical),
            Ok(body) => Obj::of(&body, "/v1/projects/order")
                .and_then(|obj| obj.str("sort_mode"))
                .map(|mode| match mode.as_deref() {
                    Some("manual") => ProjectSortMode::Manual,
                    _ => ProjectSortMode::Alphabetical,
                })
                .map_err(malformed("/v1/projects/order")),
            Err(error) => Err(error),
        }
    }

    /// Drops the saved project order, so projects sort by name again.
    pub async fn sort_projects_alphabetically(&self) -> Result<(), SessionError> {
        self.write_json_empty(
            "PUT",
            "/v1/projects/order",
            &json!({"ordered_project_ids": null}),
        )
        .await
    }

    async fn project_config(
        &self,
        project: &ProjectSummary,
    ) -> Result<Map<String, Value>, SessionError> {
        let Some(id) = &project.id else {
            return Ok(Map::new());
        };
        let path = resource_path("/v1/projects", id, "")?;
        let body = self.get_json(&path, &[]).await?;
        Obj::of(&body, &path)
            .and_then(|obj| Ok(obj.obj("config")?.map(|c| c.0.clone()).unwrap_or_default()))
            .map_err(malformed(&path))
    }

    async fn update_project_config(
        &self,
        project: &ProjectSummary,
        update: impl FnOnce(&Map<String, Value>) -> Value,
    ) -> Result<ProjectSummary, SessionError> {
        dispatched!(self, {
            let config = self.project_config(project).await?;
            let project = if project.id.is_some() {
                project.clone()
            } else {
                self.rename_project_rows(project, &project.name).await?
            };
            let path = format!("/v1/projects/{}", promoted_id(&project)?);
            let ack = self
                .write_json("PATCH", &path, &json!({"config": update(&config)}))
                .await?;
            super::projects::project_from(&ack).map_err(uncertain_ack(&path))
        })
    }
}

fn promoted_id(project: &ProjectSummary) -> Result<&str, SessionError> {
    project
        .id
        .as_deref()
        .ok_or_else(|| uncertain("the promoted project has no id"))
}

#[cfg(test)]
#[path = "project_settings_tests.rs"]
mod tests;
