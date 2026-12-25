use serde_json::{Value, json};

use super::automations::AutomationGrant;
use super::requests::{
    cursor_query, invalid_input, malformed, rejected, rejection_message, resource_path,
    session_path, uncertain_ack, validate_identifier, validate_ids,
};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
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

fn workflow_path(id: &str) -> Result<String, SessionError> {
    resource_path("/v1/workflows", id, "")
}

fn detail_from(path: &str, value: &Value) -> Result<WorkflowDetail, SessionError> {
    WorkflowDetail::from_value(value).map_err(uncertain_ack(path))
}

fn refuses_expected_description(body: &[u8]) -> bool {
    let Ok(value) = serde_json::from_slice::<Value>(body) else {
        return false;
    };
    value
        .get("detail")
        .and_then(Value::as_array)
        .is_some_and(|issues| {
            issues.iter().any(|issue| {
                issue.get("type").and_then(Value::as_str) == Some("extra_forbidden")
                    && issue
                        .get("loc")
                        .and_then(Value::as_array)
                        .and_then(|loc| loc.last())
                        .and_then(Value::as_str)
                        .is_some_and(|field| {
                            field == "expected_description" || field == "description_source"
                        })
            })
        })
}

fn checked_text(value: &str, what: &str, limit: usize) -> Result<String, SessionError> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return Err(invalid_input(format!("Enter the workflow's {what}.")));
    }
    if trimmed.chars().count() > limit {
        return Err(invalid_input(format!(
            "Keep the workflow's {what} to {limit} characters."
        )));
    }
    Ok(trimmed.to_owned())
}

impl<T: HttpTransport> ClientCore<T> {
    /// One page of the caller's workflows by name, drafts included (`GET /v1/workflows`).
    pub async fn workflows(&self, after: Option<&str>) -> Result<WorkflowPage, SessionError> {
        self.workflow_page("/v1/workflows", OWNED_PAGE_SIZE, after, false)
            .await
    }

    /// One page of the workflows other people shared with the caller, by id (`GET /v1/workflows/shared`).
    pub async fn shared_workflows(
        &self,
        after: Option<&str>,
    ) -> Result<WorkflowPage, SessionError> {
        self.workflow_page("/v1/workflows/shared", SHARED_PAGE_SIZE, after, true)
            .await
    }

    async fn workflow_page(
        &self,
        path: &str,
        limit: u32,
        after: Option<&str>,
        shared: bool,
    ) -> Result<WorkflowPage, SessionError> {
        self.get_decoded(path, &cursor_query(limit, after), |value| {
            if shared {
                WorkflowPage::from_shared_value(value)
            } else {
                WorkflowPage::from_owned_value(value)
            }
        })
        .await
    }

    /// A workflow with its steps (`GET /v1/workflows/{id}`), the caller's or one shared with them.
    pub async fn workflow(&self, id: &str) -> Result<WorkflowDetail, SessionError> {
        let path = workflow_path(id)?;
        self.get_decoded(&path, &[], WorkflowDetail::from_value)
            .await
    }

    /// Saves a draft with no steps (`POST /v1/workflows`), before its planning chat starts.
    pub async fn create_workflow_draft(
        &self,
        name: &str,
        description: &str,
    ) -> Result<WorkflowDetail, SessionError> {
        let name = checked_text(name, "name", NAME_MAX_CHARS)?;
        let description = checked_text(description, "description", DESCRIPTION_MAX_CHARS)?;
        let body = json!({"name": name, "description": description, "steps": []});
        self.write_acked("POST", "/v1/workflows", &body, WorkflowDetail::from_value)
            .await
    }

    /// Copies a workflow's saved plan into a new one of the caller's, without its planning chat or runs, named "Name (copy)" or the next free "(copy N)".
    pub async fn clone_workflow(&self, id: &str) -> Result<WorkflowDetail, SessionError> {
        dispatched!(self, {
            let path = workflow_path(id)?;
            let value = self.get_json(&path, &[]).await?;
            let source = WorkflowDetail::from_value(&value).map_err(malformed(&path))?;
            for copy in 1..=MAX_CLONE_NAMES {
                let body = json!({
                    "name": clone_name(&source.workflow.name, copy),
                    "description": source.workflow.description,
                    "steps": steps_json(&source.steps),
                });
                // A taken name tries the next one.
                if let Ok(saved) = self
                    .write_json_or_conflict("POST", "/v1/workflows", &body)
                    .await?
                {
                    return detail_from("/v1/workflows", &saved);
                }
            }
            Err(rejected(
                409,
                "Every copy name is taken. Rename a copy and try again.",
            ))
        })
    }

    /// Applies a reviewed proposal: its steps and, when it has one, the description the user chose (`PATCH /v1/workflows/{id}`).
    pub async fn save_workflow_plan(
        &self,
        id: &str,
        steps: &[PlanStep],
        description: Option<&DescriptionWrite>,
    ) -> Result<WorkflowDetail, SessionError> {
        dispatched!(self, {
            let path = workflow_path(id)?;
            let body = json_map!(
                "steps" => steps_json(steps);
                "description" => description.map(|w| &w.description),
                "expected_description" => description.map(|w| &w.expected_description),
                "description_source" => description.map(|w| &w.description_source),
            );
            let prepared = self.prepare("PATCH", &path, &[], Some(&body))?;
            let response = self.write_allowing(prepared, Some(422)).await?;
            if response.status == 422 {
                if description.is_some() && refuses_expected_description(&response.body) {
                    let steps_only = json!({"steps": steps_json(steps)});
                    let value = self.write_json("PATCH", &path, &steps_only).await?;
                    return detail_from(&path, &value);
                }
                return Err(rejected(422, rejection_message(&response.body, 422)));
            }
            let value = super::requests::acknowledgement(&path, &response)?;
            detail_from(&path, &value)
        })
    }

    async fn patch_workflow(&self, id: &str, body: &Value) -> Result<WorkflowDetail, SessionError> {
        self.write_acked(
            "PATCH",
            &workflow_path(id)?,
            body,
            WorkflowDetail::from_value,
        )
        .await
    }

    /// Replaces the description with the user's own wording, which clears its source.
    pub async fn save_workflow_description(
        &self,
        id: &str,
        description: &str,
    ) -> Result<WorkflowDetail, SessionError> {
        let description = checked_text(description, "description", DESCRIPTION_MAX_CHARS)?;
        self.patch_workflow(id, &json!({"description": description}))
            .await
    }

    /// Keeps `session_id` as the workflow's planning chat, so it reopens on any device.
    pub async fn set_workflow_planning_session(
        &self,
        id: &str,
        session_id: &str,
    ) -> Result<WorkflowDetail, SessionError> {
        validate_identifier(session_id)?;
        self.patch_workflow(id, &json!({"planning_session_id": session_id}))
            .await
    }

    /// Deletes one of the caller's workflows; its runs' sessions stay.
    pub async fn delete_workflow(&self, id: &str) -> Result<(), SessionError> {
        self.delete(&workflow_path(id)?).await
    }

    /// One page of the sessions that ran a workflow, newest first, before `before`; only `session_id`'s runs when given (`GET /v1/workflows/{id}/runs`).
    pub async fn workflow_runs(
        &self,
        id: &str,
        before: Option<&str>,
        session_id: Option<&str>,
    ) -> Result<WorkflowRunPage, SessionError> {
        let path = resource_path("/v1/workflows", id, "/runs")?;
        let mut query = vec![("limit", RUNS_PAGE_SIZE.to_string())];
        if let Some(before) = before {
            query.push(("before", before.to_owned()));
        }
        if let Some(session_id) = session_id {
            validate_identifier(session_id)?;
            query.push(("session_id", session_id.to_owned()));
        }
        self.get_decoded(&path, &query, WorkflowRunPage::from_value)
            .await
    }

    /// The workflow runs below run `run_id` of session `session_id`, after `after` (`GET /v1/workflows/{id}/runs/{run_id}/descendant_runs`).
    pub async fn workflow_run_descendants(
        &self,
        workflow_id: &str,
        run_id: &str,
        session_id: &str,
        after: Option<&str>,
    ) -> Result<WorkflowRunPage, SessionError> {
        validate_ids(&[run_id, session_id])?;
        let path = resource_path(
            "/v1/workflows",
            workflow_id,
            &format!("/runs/{run_id}/descendant_runs"),
        )?;
        let mut query = cursor_query(RUNS_PAGE_SIZE, after);
        query.push(("session_id", session_id.to_owned()));
        self.get_decoded(&path, &query, WorkflowRunPage::from_value)
            .await
    }

    /// The plans the newest runs of automation `id` follow (`GET /v1/scheduled-tasks/{id}/run-steps`), two pages of 50 runs at most, as many as its history shows.
    pub async fn automation_run_steps(
        &self,
        id: &str,
    ) -> Result<Vec<AutomationRunSteps>, SessionError> {
        dispatched!(self, {
            let path = resource_path("/v1/scheduled-tasks", id, "/run-steps")?;
            let query = [("limit", RUN_STEPS_PAGE_SIZE.to_string())];
            self.collect_pages(&path, &query, RUN_STEPS_PAGES, |value, after| {
                let (page, next) = run_steps_page(value).map_err(malformed(&path))?;
                Ok((page, next.filter(|cursor| after != Some(cursor.as_str()))))
            })
            .await
        })
    }

    /// Where journal entry `entry_id` sits in session `session_id`'s journal: just after the entry before it, or first; `None` when the journal doesn't hold it (the server refuses it as a cursor).
    pub async fn journal_entry_position(
        &self,
        session_id: &str,
        entry_id: &str,
    ) -> Result<Option<i64>, SessionError> {
        dispatched!(self, {
            let path = session_path(session_id, "/journal")?;
            validate_identifier(entry_id)?;
            let query = [
                ("order", "desc".to_owned()),
                ("after", entry_id.to_owned()),
                ("limit", "1".to_owned()),
            ];
            let value = match self.get_json(&path, &query).await {
                Err(SessionError::HttpStatus { status: 400 }) => return Ok(None),
                other => other?,
            };
            let page = JournalPage::from_value(&value).map_err(malformed(&path))?;
            Ok(Some(
                page.data
                    .first()
                    .map_or(0, |entry| entry.position.saturating_add(1)),
            ))
        })
    }

    /// Everyone a workflow is shared with, at read access; only its owner may list them.
    pub async fn workflow_grants(&self, id: &str) -> Result<Vec<AutomationGrant>, SessionError> {
        dispatch!(
            self,
            self.read_grants(&resource_path("/v1/workflows", id, "/permissions")?)
                .await
        )
    }

    /// Shares a workflow with `user_id`, who may view, run and copy it.
    pub async fn grant_workflow_access(&self, id: &str, user_id: &str) -> Result<(), SessionError> {
        dispatch!(
            self,
            self.grant_read_access(
                &resource_path("/v1/workflows", id, "/permissions")?,
                user_id
            )
            .await
        )
    }

    /// Stops sharing a workflow with `user_id`.
    pub async fn revoke_workflow_access(
        &self,
        id: &str,
        user_id: &str,
    ) -> Result<(), SessionError> {
        dispatch!(
            self,
            self.revoke_access(
                &resource_path("/v1/workflows", id, "/permissions")?,
                user_id
            )
            .await
        )
    }
}

#[cfg(test)]
#[path = "workflows_tests.rs"]
mod tests;
