//! The caller's projects (sidebar folders).

use std::collections::{BTreeSet, HashMap};

use omnigent_protocol::FromWire;
use omnigent_protocol::sessions::{SessionList, SessionListItem, SessionStatus};
use serde_json::{Value, json};

use super::requests::{
    invalid_input, malformed, malformed_detail, page_query, resource_path, session_path, uncertain,
    uncertain_ack,
};
use super::sessions::{
    EXPAND_FAMILIES, PROJECT_LABEL, SessionPage, SessionSummary, decode_snapshot_value,
};
use super::{ClientEvent, SessionError, lock};

pub const MAX_PROJECT_NAME_CHARS: usize = 120;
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
            family: family.map(|f| f.id.clone()),
            representative: family.and_then(|f| f.representative_id.clone()),
            nested: family.is_some_and(|f| f.nests(&row.id)),
            working: row.status == SessionStatus::Running
                || row
                    .pending_elicitations_count
                    .value()
                    .is_some_and(|c| *c > 0)
                || row.background_work_running.value() == Some(&true),
        }
    }
}
client_records! {
    uniffi pub struct ProjectSummary { id: Option<String>, name: String, icon: Option<String>, ?muted: bool }
}
impl_fns! {
    ProjectSummary {
        #[must_use] pub fn contains(&self, session: &SessionSummary, viewer_id: Option<&str>) -> bool =>
            self.contains_filing(session.owner.as_deref(), session.project_id.as_deref(), session.project_label.as_deref(), viewer_id);
        #[must_use] pub fn contains_filing(&self, owner: Option<&str>, project_id: Option<&str>, label: Option<&str>, viewer_id: Option<&str>) -> bool =>
            owner.is_none_or(|o| Some(o) == viewer_id)
                && (self.id.as_deref().is_some_and(|id| Some(id) == project_id) || label == Some(self.name.as_str()));
    }
}
fns! {
    #[must_use] pub fn project_members(projects: &[ProjectSummary], sessions: &[SessionSummary], viewer_id: Option<&str>) -> Vec<Vec<String>> => {
        let loaded: HashMap<_, _> = sessions.iter().map(|r| (r.id.as_str(), r)).collect();
        projects.iter().map(|project| {
            sessions.iter().filter(|session| {
                let rep = session.family.as_ref().and_then(|f| f.representative_id.as_deref())
                    .and_then(|id| loaded.get(id).copied()).unwrap_or(session);
                session.is_owned_by(viewer_id) && project.contains(rep, viewer_id)
            }).map(|s| s.id.clone()).collect()
        }).collect()
    };
    pub(super) fn project_from(value: &Value) -> Result<ProjectSummary, String> => {
        let name = value.get("name").and_then(Value::as_str).filter(|n| !n.is_empty()).ok_or("a project without a name")?.to_owned();
        let id = match value.get("id") {
            None | Some(Value::Null) => None,
            Some(Value::String(id)) if !id.is_empty() => Some(id.clone()),
            Some(other) => return Err(format!("project id {other} is not a string")),
        };
        let icon = value.get("icon").or_else(|| value.get("config").and_then(|c| c.get("icon")))
            .and_then(Value::as_str).filter(|i| !i.is_empty()).map(str::to_owned);
        let muted = id.is_some()
            && value.get("muted").or_else(|| value.pointer("/config/muted")).and_then(Value::as_bool) == Some(true);
        Ok(ProjectSummary { id, name, icon, muted })
    };
    fn validate_name(name: &str) -> Result<String, SessionError> => {
        let cleaned = name.trim();
        if cleaned.is_empty() || cleaned.chars().count() > MAX_PROJECT_NAME_CHARS { return Err(SessionError::InvalidTitle); }
        Ok(cleaned.to_owned())
    };
}
client_methods! {
    pub async fn project_session_page(&self, name: &str, after: Option<&str>, limit: u32) -> SessionPage => {
        let result = async {
            let mut query = page_query(after, limit)?;
            query.extend([
                ("sort_by", "updated_at".to_owned()), ("visibility", "mine".to_owned()),
                ("project", name.to_owned()), (EXPAND_FAMILIES.0, EXPAND_FAMILIES.1.to_owned()),
            ]);
            self.read_list(&query, after).await
        }.await;
        if let Ok(page) = &result && !page.sessions.is_empty() {
            lock(&self.state).events.push(ClientEvent::SessionsChanged { sessions: page.sessions.clone() });
        }
        self.dispatch();
        result.map(|mut page| { page.sessions.retain(|s| !s.is_archived); page })
    };
    pub async fn projects(&self) -> Vec<ProjectSummary> => {
        let result = dispatch!(self, self.get_json("/v1/sessions/projects", &[]).await);
        if matches!(result, Err(SessionError::HttpStatus { status: 404 })) { return Ok(Vec::new()); }
        let bad = malformed("/v1/sessions/projects");
        result?.as_array().ok_or_else(|| bad("not a list".into()))?.iter().map(project_from).collect::<Result<_, _>>().map_err(bad)
    };
    pub async fn create_project(&self, name: &str) -> ProjectSummary => dispatch!(self, self.create_project_row(name).await);
    async fn create_project_row(&self, name: &str) -> ProjectSummary => {
        let created = self.write_json("POST", "/v1/projects", &json!({"name": validate_name(name)?})).await?;
        project_from(&created).map_err(uncertain_ack("/v1/projects"))
    };
    pub async fn rename_project(&self, project: &ProjectSummary, new_name: &str) -> ProjectSummary =>
        dispatch!(self, self.rename_project_rows(project, new_name).await);
    pub(super) async fn rename_project_rows(&self, project: &ProjectSummary, new_name: &str) -> ProjectSummary => {
        let name = validate_name(new_name)?;
        let renamed = if let Some(id) = &project.id {
            let path = resource_path("/v1/projects", id, "")?;
            let ack = self.write_json("PATCH", &path, &json!({"name": name})).await?;
            project_from(&ack).map_err(uncertain_ack(&path))?
        } else { self.create_project_row(&name).await? };
        let Some(id) = renamed.id.clone() else { return Err(uncertain("the renamed project has no id")); };
        let refile = json!({"project_id": id, "labels": {PROJECT_LABEL: ""}});
        for member in self.project_members(&project.name).await? {
            if member.nested { continue; }
            self.patch_member(&member.id, &refile).await?;
            if let Some(family_id) = &member.family { self.refresh_family(family_id, &member.id).await; }
        }
        Ok(renamed)
    };
    pub dispatched delete_project(&self, project: &ProjectSummary) -> () => {
        let unfile = json!({"archived": true, "project_id": "", "labels": {PROJECT_LABEL: ""}});
        let archive = json!({"archived": true});
        let members = self.project_members(&project.name).await?;
        let (mut first_failure, mut left) = (None, BTreeSet::new());
        for member in members.iter().filter(|m| !m.nested) {
            match self.patch_member(&member.id, &unfile).await {
                Ok(()) => { left.insert(member.id.as_str()); }
                Err(error) => { first_failure.get_or_insert(error); }
            }
        }
        for member in members.iter().filter(|m| m.nested) {
            let result = if member.representative.as_deref().is_some_and(|r| left.contains(r)) {
                self.patch_member(&member.id, &archive).await
            } else { Err(invalid_input(REPRESENTATIVE_UNAVAILABLE)) };
            if let Err(error) = result { first_failure.get_or_insert(error); }
        }
        if let Some(error) = first_failure { return Err(error); }
        if let Some(id) = &project.id {
            let path = resource_path("/v1/projects", id, "")?;
            self.write(self.prepare("DELETE", &path, &[], None)?).await?;
        }
        Ok(())
    };
    pub async fn project_working_sessions(&self, project: &ProjectSummary) -> u32 => {
        let working = dispatch!(self, self.project_members(&project.name).await)?.iter().filter(|m| m.working).count();
        Ok(u32::try_from(working).unwrap_or(u32::MAX))
    };
    pub dispatched save_project_order(&self, projects: &[ProjectSummary]) -> Vec<ProjectSummary> => {
        let mut ordered = Vec::with_capacity(projects.len());
        for project in projects {
            ordered.push(if project.id.is_some() { project.clone() } else { self.rename_project_rows(project, &project.name).await? });
        }
        let ids: Vec<&str> = ordered.iter().filter_map(|p| p.id.as_deref()).collect();
        self.write_json("PUT", "/v1/projects/order", &json!({"ordered_project_ids": ids})).await?;
        Ok(ordered)
    };
    async fn project_members(&self, name: &str) -> Vec<ProjectMember> => {
        let (mut members, mut cursors, mut after) = (Vec::new(), BTreeSet::new(), None::<String>);
        loop {
            let mut query = page_query(after.as_deref(), 100)?;
            query.extend([
                ("sort_by", "updated_at".to_owned()), ("visibility", "all".to_owned()),
                ("include_archived", "true".to_owned()), ("project", name.to_owned()),
            ]);
            let response = self.read(self.prepare("GET", "/v1/sessions", &query, None)?).await?;
            let page = SessionList::from_json(&response.body).map_err(|e| malformed_detail(format!("/v1/sessions?project: {e}")))?;
            members.extend(page.data.iter().map(ProjectMember::from));
            match page.next_cursor(after.as_deref()).map_err(|_| SessionError::InvalidPagination)?.map(str::to_owned) {
                None => return Ok(members),
                Some(c) if !cursors.insert(c.clone()) => return Err(SessionError::InvalidPagination),
                Some(c) => after = Some(c),
            }
        }
    };
    async fn patch_member(&self, session_id: &str, body: &Value) -> () => {
        let path = session_path(session_id, "")?;
        let epoch = lock(&self.state).metadata_epoch(session_id);
        let decoded = decode_snapshot_value(self.write_json("PATCH", &path, body).await?).map_err(uncertain_ack(&path))?;
        let mut state = lock(&self.state);
        let updated = state.accept_projection(&decoded.projection, epoch)?;
        state.events.push(ClientEvent::SessionsChanged { sessions: vec![updated] });
        state.events.push(ClientEvent::InventoryInvalidated);
        Ok(())
    };
}

#[cfg(test)]
#[path = "projects_tests.rs"]
mod tests;
