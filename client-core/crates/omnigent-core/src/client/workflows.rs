use serde_json::{Value, json};

use super::SessionError;
use super::automations::AutomationGrant;
use super::requests::{
    cursor_query, invalid_input, malformed, rejected, rejection_message, resource_path,
    session_path, uncertain_ack, validate_identifier, validate_ids,
};
use crate::session_journal::{JournalPage, PlanStep};
use crate::workflows::automation_runs::{AutomationRunSteps, run_steps_page};
use crate::workflows::proposal::DescriptionWrite;
use crate::workflows::{
    DESCRIPTION_MAX_CHARS, NAME_MAX_CHARS, WorkflowDetail, WorkflowPage, WorkflowRunPage,
    clone_name, steps_json,
};

const OWNED_PAGE_SIZE: u32 = 200;
const SHARED_PAGE_SIZE: u32 = 100;
const RUNS_PAGE_SIZE: u32 = 20;
const RUN_STEPS_PAGE_SIZE: u32 = 50;
const RUN_STEPS_PAGES: usize = 2;
const MAX_CLONE_NAMES: u32 = 100;

fns! {
    fn workflow_path(id: &str) -> Result<String, SessionError> => resource_path("/v1/workflows", id, "");
    fn detail_from(path: &str, value: &Value) -> Result<WorkflowDetail, SessionError> =>
        WorkflowDetail::from_value(value).map_err(uncertain_ack(path));
    fn refuses_expected_description(body: &[u8]) -> bool => {
        let Ok(value) = serde_json::from_slice::<Value>(body) else { return false; };
        value.get("detail").and_then(Value::as_array).is_some_and(|issues| issues.iter().any(|i| {
            i.get("type").and_then(Value::as_str) == Some("extra_forbidden")
                && i.get("loc").and_then(Value::as_array).and_then(|l| l.last()).and_then(Value::as_str)
                    .is_some_and(|f| f == "expected_description" || f == "description_source")
        }))
    };
    fn checked_text(value: &str, what: &str, limit: usize) -> Result<String, SessionError> => {
        let trimmed = value.trim();
        if trimmed.is_empty() { return Err(invalid_input(format!("Enter the workflow's {what}."))); }
        if trimmed.chars().count() > limit { return Err(invalid_input(format!("Keep the workflow's {what} to {limit} characters."))); }
        Ok(trimmed.to_owned())
    };
}
client_methods! {
    pub async fn workflows(&self, after: Option<&str>) -> WorkflowPage =>
        self.workflow_page("/v1/workflows", OWNED_PAGE_SIZE, after, false).await;
    pub async fn shared_workflows(&self, after: Option<&str>) -> WorkflowPage =>
        self.workflow_page("/v1/workflows/shared", SHARED_PAGE_SIZE, after, true).await;
    async fn workflow_page(&self, path: &str, limit: u32, after: Option<&str>, shared: bool) -> WorkflowPage =>
        self.get_decoded(path, &cursor_query(limit, after), |v| if shared { WorkflowPage::from_shared_value(v) } else { WorkflowPage::from_owned_value(v) }).await;
    pub get workflow(&self, id: &str) -> WorkflowDetail => (&workflow_path(id)?, &[], WorkflowDetail::from_value);
    pub async fn create_workflow_draft(&self, name: &str, description: &str) -> WorkflowDetail => {
        let body = json!({"name": checked_text(name, "name", NAME_MAX_CHARS)?, "description": checked_text(description, "description", DESCRIPTION_MAX_CHARS)?, "steps": []});
        self.write_acked("POST", "/v1/workflows", &body, WorkflowDetail::from_value).await
    };
    pub dispatched clone_workflow(&self, id: &str) -> WorkflowDetail => {
        let path = workflow_path(id)?;
        let source = WorkflowDetail::from_value(&self.get_json(&path, &[]).await?).map_err(malformed(&path))?;
        for copy in 1..=MAX_CLONE_NAMES {
            let body = json!({ "name": clone_name(&source.workflow.name, copy), "description": source.workflow.description, "steps": steps_json(&source.steps) });
            if let Ok(saved) = self.write_json_or_conflict("POST", "/v1/workflows", &body).await? {
                return detail_from("/v1/workflows", &saved);
            }
        }
        Err(rejected(409, "Every copy name is taken. Rename a copy and try again."))
    };
    pub dispatched save_workflow_plan(&self, id: &str, steps: &[PlanStep], description: Option<&DescriptionWrite>) -> WorkflowDetail => {
        let path = workflow_path(id)?;
        let body = json_map!(
            "steps" => steps_json(steps);
            "description" => description.map(|w| &w.description),
            "expected_description" => description.map(|w| &w.expected_description),
            "description_source" => description.map(|w| &w.description_source),
        );
        let response = self.write_allowing(self.prepare("PATCH", &path, &[], Some(&body))?, Some(422)).await?;
        if response.status == 422 {
            if description.is_some() && refuses_expected_description(&response.body) {
                let value = self.write_json("PATCH", &path, &json!({"steps": steps_json(steps)})).await?;
                return detail_from(&path, &value);
            }
            return Err(rejected(422, rejection_message(&response.body, 422)));
        }
        detail_from(&path, &super::requests::acknowledgement(&path, &response)?)
    };
    write_ack patch_workflow(&self, id: &str, body: &Value) -> WorkflowDetail => ("PATCH", &workflow_path(id)?, body, WorkflowDetail::from_value);
    pub async fn save_workflow_description(&self, id: &str, description: &str) -> WorkflowDetail =>
        self.patch_workflow(id, &json!({"description": checked_text(description, "description", DESCRIPTION_MAX_CHARS)?})).await;
    pub async fn set_workflow_planning_session(&self, id: &str, session_id: &str) -> WorkflowDetail => {
        validate_identifier(session_id)?;
        self.patch_workflow(id, &json!({"planning_session_id": session_id})).await
    };
    pub delete delete_workflow(&self, id: &str) => &workflow_path(id)?;
    pub async fn workflow_runs(&self, id: &str, before: Option<&str>, session_id: Option<&str>) -> WorkflowRunPage => {
        let path = resource_path("/v1/workflows", id, "/runs")?;
        let mut query = vec![("limit", RUNS_PAGE_SIZE.to_string())];
        if let Some(before) = before { query.push(("before", before.to_owned())); }
        if let Some(session_id) = session_id {
            validate_identifier(session_id)?;
            query.push(("session_id", session_id.to_owned()));
        }
        self.get_decoded(&path, &query, WorkflowRunPage::from_value).await
    };
    pub async fn workflow_run_descendants(&self, workflow_id: &str, run_id: &str, session_id: &str, after: Option<&str>) -> WorkflowRunPage => {
        validate_ids(&[run_id, session_id])?;
        let path = resource_path("/v1/workflows", workflow_id, &format!("/runs/{run_id}/descendant_runs"))?;
        let mut query = cursor_query(RUNS_PAGE_SIZE, after);
        query.push(("session_id", session_id.to_owned()));
        self.get_decoded(&path, &query, WorkflowRunPage::from_value).await
    };
    pub dispatched automation_run_steps(&self, id: &str) -> Vec<AutomationRunSteps> => {
        let path = resource_path("/v1/scheduled-tasks", id, "/run-steps")?;
        self.collect_pages(&path, &[("limit", RUN_STEPS_PAGE_SIZE.to_string())], RUN_STEPS_PAGES, |value, after| {
            let (page, next) = run_steps_page(value).map_err(malformed(&path))?;
            Ok((page, next.filter(|c| after != Some(c.as_str()))))
        }).await
    };
    pub dispatched journal_entry_position(&self, session_id: &str, entry_id: &str) -> Option<i64> => {
        let path = session_path(session_id, "/journal")?;
        validate_identifier(entry_id)?;
        let query = [("order", "desc".to_owned()), ("after", entry_id.to_owned()), ("limit", "1".to_owned())];
        let value = match self.get_json(&path, &query).await {
            Err(SessionError::HttpStatus { status: 400 }) => return Ok(None),
            other => other?,
        };
        let page = JournalPage::from_value(&value).map_err(malformed(&path))?;
        Ok(Some(page.data.first().map_or(0, |e| e.position.saturating_add(1))))
    };
    pub async fn workflow_grants(&self, id: &str) -> Vec<AutomationGrant> =>
        dispatch!(self, self.read_grants(&resource_path("/v1/workflows", id, "/permissions")?).await);
    pub async fn grant_workflow_access(&self, id: &str, user_id: &str) -> () =>
        dispatch!(self, self.grant_read_access(&resource_path("/v1/workflows", id, "/permissions")?, user_id).await);
    pub async fn revoke_workflow_access(&self, id: &str, user_id: &str) -> () =>
        dispatch!(self, self.revoke_access(&resource_path("/v1/workflows", id, "/permissions")?, user_id).await);
}

#[cfg(test)]
#[path = "workflows_tests.rs"]
mod tests;
