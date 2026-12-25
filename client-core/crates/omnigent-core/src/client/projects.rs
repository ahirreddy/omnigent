//! The caller's projects (sidebar folders): `GET /v1/sessions/projects` lists them, and `/v1/projects` creates, renames and deletes first-class ones.

use std::collections::{BTreeSet, HashMap};

use omnigent_protocol::FromWire;
use omnigent_protocol::sessions::{SessionList, SessionListItem, SessionStatus};
use serde_json::{Value, json};

use super::requests::{
    invalid_input, malformed, page_query, session_path, uncertain, uncertain_ack,
    validate_identifier,
};
use super::sessions::{
    EXPAND_FAMILIES, PROJECT_LABEL, SessionPage, SessionSummary, decode_snapshot_value,
};
use super::{ClientCore, ClientEvent, SessionError, lock};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

/// The longest project name the server accepts.
pub const MAX_PROJECT_NAME_CHARS: usize = 120;

/// Why a nested member of a deleted project is left in place: its representative is not filed there, or could not leave it.
pub const REPRESENTATIVE_UNAVAILABLE: &str = "Family representative is unavailable";

struct ProjectMember {
    id: String,
    family: Option<String>,
    representative: Option<String>,
    nested: bool,
    working: bool,
}

impl From<&SessionListItem> for ProjectMember {
    fn from(row: &SessionListItem) -> Self {
        let family = row.family.value();
        Self {
            id: row.id.clone(),
            family: family.map(|family| family.id.clone()),
            representative: family.and_then(|family| family.representative_id.clone()),
            nested: family.is_some_and(|family| family.nests(&row.id)),
            working: row.status == SessionStatus::Running
                || row
                    .pending_elicitations_count
                    .value()
                    .is_some_and(|count| *count > 0)
                || row.background_work_running.value() == Some(&true),
        }
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ProjectSummary => "One of the caller's projects." {
        pub id: Option<String> => "The first-class project id; `None` for a legacy label-only project.",
        pub name: String => "The name.",
        pub icon: Option<String> => "An emoji icon (`config.icon`), when set.",
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub muted: bool => "This viewer muted the sessions filed in this project.",
    }
}

impl ProjectSummary {
    /// Whether `session` is filed here and owned by `viewer_id` (filing is owner-only).
    #[must_use]
    pub fn contains(&self, session: &SessionSummary, viewer_id: Option<&str>) -> bool {
        self.contains_filing(
            session.owner.as_deref(),
            session.project_id.as_deref(),
            session.project_label.as_deref(),
            viewer_id,
        )
    }

    /// Matches the viewer's first-class folder or its legacy label on a session row.
    #[must_use]
    pub fn contains_filing(
        &self,
        owner: Option<&str>,
        project_id: Option<&str>,
        label: Option<&str>,
        viewer_id: Option<&str>,
    ) -> bool {
        owner.is_none_or(|owner| Some(owner) == viewer_id)
            && (self.id.as_deref().is_some_and(|id| Some(id) == project_id)
                || label == Some(self.name.as_str()))
    }
}

/// The ids of `projects` grouping `sessions` (in the given order), one list per project.
#[must_use]
pub fn project_members(
    projects: &[ProjectSummary],
    sessions: &[SessionSummary],
    viewer_id: Option<&str>,
) -> Vec<Vec<String>> {
    let loaded: HashMap<_, _> = sessions.iter().map(|row| (row.id.as_str(), row)).collect();
    projects
        .iter()
        .map(|project| {
            sessions
                .iter()
                .filter(|session| {
                    let representative = session
                        .family
                        .as_ref()
                        .and_then(|family| family.representative_id.as_deref())
                        .and_then(|id| loaded.get(id).copied())
                        .unwrap_or(session);
                    session.is_owned_by(viewer_id) && project.contains(representative, viewer_id)
                })
                .map(|session| session.id.clone())
                .collect()
        })
        .collect()
}

pub(super) fn project_from(value: &Value) -> Result<ProjectSummary, String> {
    let name = value
        .get("name")
        .and_then(Value::as_str)
        .filter(|name| !name.is_empty())
        .ok_or("a project without a name")?
        .to_owned();
    let id = match value.get("id") {
        None | Some(Value::Null) => None,
        Some(Value::String(id)) if !id.is_empty() => Some(id.clone()),
        Some(other) => return Err(format!("project id {other} is not a string")),
    };
    let icon = value
        .get("icon")
        .or_else(|| value.get("config").and_then(|config| config.get("icon")))
        .and_then(Value::as_str)
        .filter(|icon| !icon.is_empty())
        .map(str::to_owned);
    let muted = id.is_some()
        && value
            .get("muted")
            .or_else(|| value.pointer("/config/muted"))
            .and_then(Value::as_bool)
            == Some(true);
    Ok(ProjectSummary {
        id,
        name,
        icon,
        muted,
    })
}

fn validate_name(name: &str) -> Result<String, SessionError> {
    let cleaned = name.trim();
    if cleaned.is_empty() || cleaned.chars().count() > MAX_PROJECT_NAME_CHARS {
        return Err(SessionError::InvalidTitle);
    }
    Ok(cleaned.to_owned())
}

impl<T: HttpTransport> ClientCore<T> {
    /// One page of the caller's unarchived sessions filed under `name`, most recently updated first (the web folder's `?project=` read, which matches ids and legacy labels).
    /// # Errors
    /// [`SessionError::InvalidPageLimit`] and [`SessionError::InvalidPagination`] before any request; the read errors; [`SessionError::MalformedResponse`].
    pub async fn project_session_page(
        &self,
        name: &str,
        after: Option<&str>,
        limit: u32,
    ) -> Result<SessionPage, SessionError> {
        let result = async {
            let mut query = page_query(after, limit)?;
            query.push(("sort_by", "updated_at".to_owned()));
            query.push(("visibility", "mine".to_owned()));
            query.push(("project", name.to_owned()));
            query.push((EXPAND_FAMILIES.0, EXPAND_FAMILIES.1.to_owned()));
            self.read_list(&query, after).await
        }
        .await;
        if let Ok(page) = &result
            && !page.sessions.is_empty()
        {
            lock(&self.state).events.push(ClientEvent::SessionsChanged {
                sessions: page.sessions.clone(),
            });
        }
        self.dispatch();
        result.map(|mut page| {
            page.sessions.retain(|session| !session.is_archived);
            page
        })
    }

    /// The caller's projects in their display order (`GET /v1/sessions/projects`).
    /// # Errors
    /// The read errors; [`SessionError::MalformedResponse`] for a body that is not a list of projects.
    pub async fn projects(&self) -> Result<Vec<ProjectSummary>, SessionError> {
        let result = self.get_json("/v1/sessions/projects", &[]).await;
        self.dispatch();
        if matches!(result, Err(SessionError::HttpStatus { status: 404 })) {
            return Ok(Vec::new());
        }
        let bad = malformed("/v1/sessions/projects");
        result?
            .as_array()
            .ok_or_else(|| bad("not a list".into()))?
            .iter()
            .map(project_from)
            .collect::<Result<_, _>>()
            .map_err(bad)
    }

    /// Creates an empty first-class project (`POST /v1/projects`).
    /// # Errors
    /// [`SessionError::InvalidTitle`] for an empty or over-long name, before any request; `Rejected` (409) for a name already in use; the write errors.
    pub async fn create_project(&self, name: &str) -> Result<ProjectSummary, SessionError> {
        let result = self.create_project_row(name).await;
        self.dispatch();
        result
    }

    async fn create_project_row(&self, name: &str) -> Result<ProjectSummary, SessionError> {
        let name = validate_name(name)?;
        let created = self
            .write_json("POST", "/v1/projects", &json!({"name": name}))
            .await?;
        project_from(&created).map_err(uncertain_ack("/v1/projects"))
    }

    /// Renames a project.
    /// # Errors
    /// [`SessionError::InvalidTitle`] before any request; the read and write errors.
    pub async fn rename_project(
        &self,
        project: &ProjectSummary,
        new_name: &str,
    ) -> Result<ProjectSummary, SessionError> {
        let result = self.rename_project_rows(project, new_name).await;
        self.dispatch();
        result
    }

    pub(super) async fn rename_project_rows(
        &self,
        project: &ProjectSummary,
        new_name: &str,
    ) -> Result<ProjectSummary, SessionError> {
        let name = validate_name(new_name)?;
        let renamed = if let Some(id) = &project.id {
            validate_identifier(id)?;
            let path = format!("/v1/projects/{id}");
            let ack = self
                .write_json("PATCH", &path, &json!({"name": name}))
                .await?;
            project_from(&ack).map_err(uncertain_ack(&path))?
        } else {
            self.create_project_row(&name).await?
        };
        let Some(id) = renamed.id.clone() else {
            return Err(uncertain("the renamed project has no id"));
        };
        let refile = json!({"project_id": id, "labels": {PROJECT_LABEL: ""}});
        for member in self.project_members(&project.name).await? {
            if member.nested {
                continue;
            }
            self.patch_member(&member.id, &refile).await?;
            if let Some(family_id) = &member.family {
                self.refresh_family(family_id, &member.id).await;
            }
        }
        Ok(renamed)
    }

    /// Deletes a project: every member is archived and removed from it (sessions are never deleted), then the first-class project itself, as the web's `useDeleteProject`.
    /// # Errors
    /// The read and write errors.
    pub async fn delete_project(&self, project: &ProjectSummary) -> Result<(), SessionError> {
        dispatched!(self, {
            let unfile = json!({"archived": true, "project_id": "", "labels": {PROJECT_LABEL: ""}});
            let archive = json!({"archived": true});
            let members = self.project_members(&project.name).await?;
            let mut first_failure = None;
            let mut left = BTreeSet::new();
            for member in members.iter().filter(|member| !member.nested) {
                match self.patch_member(&member.id, &unfile).await {
                    Ok(()) => {
                        left.insert(member.id.as_str());
                    }
                    Err(error) => {
                        first_failure.get_or_insert(error);
                    }
                }
            }
            for member in members.iter().filter(|member| member.nested) {
                let result = if member
                    .representative
                    .as_deref()
                    .is_some_and(|representative| left.contains(representative))
                {
                    self.patch_member(&member.id, &archive).await
                } else {
                    Err(invalid_input(REPRESENTATIVE_UNAVAILABLE))
                };
                if let Err(error) = result {
                    first_failure.get_or_insert(error);
                }
            }
            if let Some(error) = first_failure {
                return Err(error);
            }
            if let Some(id) = &project.id {
                validate_identifier(id)?;
                let path = format!("/v1/projects/{id}");
                self.write(self.prepare("DELETE", &path, &[], None)?)
                    .await?;
            }
            Ok(())
        })
    }

    /// How many of `project`'s sessions, archived included, have an agent still working, which deleting the project stops: the web asks before it deletes them.
    /// # Errors
    /// The read errors; [`SessionError::MalformedResponse`]; `InvalidPagination`.
    pub async fn project_working_sessions(
        &self,
        project: &ProjectSummary,
    ) -> Result<u32, SessionError> {
        let result = self.project_members(&project.name).await;
        self.dispatch();
        let working = result?.iter().filter(|member| member.working).count();
        Ok(u32::try_from(working).unwrap_or(u32::MAX))
    }

    /// Saves `projects` as the caller's manual order (`PUT /v1/projects/order`), as the web's `useSaveProjectOrder`: label-only projects are promoted first so every entry has an id.
    /// # Errors
    /// The promotion's errors (see [`Self::rename_project`]); the write errors.
    pub async fn save_project_order(
        &self,
        projects: &[ProjectSummary],
    ) -> Result<Vec<ProjectSummary>, SessionError> {
        dispatched!(self, {
            let mut ordered = Vec::with_capacity(projects.len());
            for project in projects {
                if project.id.is_some() {
                    ordered.push(project.clone());
                } else {
                    ordered.push(self.rename_project_rows(project, &project.name).await?);
                }
            }
            let ids: Vec<&str> = ordered
                .iter()
                .filter_map(|project| project.id.as_deref())
                .collect();
            self.write_json(
                "PUT",
                "/v1/projects/order",
                &json!({"ordered_project_ids": ids}),
            )
            .await?;
            Ok(ordered)
        })
    }

    async fn project_members(&self, name: &str) -> Result<Vec<ProjectMember>, SessionError> {
        let mut members = Vec::new();
        let mut cursors = BTreeSet::new();
        let mut after: Option<String> = None;
        loop {
            let mut query = page_query(after.as_deref(), 100)?;
            query.push(("sort_by", "updated_at".to_owned()));
            query.push(("visibility", "all".to_owned()));
            query.push(("include_archived", "true".to_owned()));
            query.push(("project", name.to_owned()));
            let response = self
                .read(self.prepare("GET", "/v1/sessions", &query, None)?)
                .await?;
            let page = SessionList::from_json(&response.body).map_err(|error| {
                SessionError::MalformedResponse {
                    detail: format!("/v1/sessions?project: {error}"),
                }
            })?;
            members.extend(page.data.iter().map(ProjectMember::from));
            let next = page
                .next_cursor(after.as_deref())
                .map_err(|_| SessionError::InvalidPagination)?
                .map(str::to_owned);
            match next {
                None => return Ok(members),
                Some(cursor) if !cursors.insert(cursor.clone()) => {
                    return Err(SessionError::InvalidPagination);
                }
                Some(cursor) => after = Some(cursor),
            }
        }
    }

    async fn patch_member(&self, session_id: &str, body: &Value) -> Result<(), SessionError> {
        let path = session_path(session_id, "")?;
        let epoch = lock(&self.state).metadata_epoch(session_id);
        let acknowledgement = self.write_json("PATCH", &path, body).await?;
        let decoded = decode_snapshot_value(acknowledgement).map_err(uncertain_ack(&path))?;
        let mut state = lock(&self.state);
        let updated = state.accept_projection(&decoded.projection, epoch)?;
        state.events.push(ClientEvent::SessionsChanged {
            sessions: vec![updated],
        });
        state.events.push(ClientEvent::InventoryInvalidated);
        Ok(())
    }
}

#[cfg(test)]
#[path = "projects_tests.rs"]
mod tests;
