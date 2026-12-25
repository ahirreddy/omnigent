use super::requests::{cursor_query, resource_path, validate_identifier, validate_ids};
use crate::workflows::{WorkflowPage, WorkflowRunPage};

const OWNED_PAGE_SIZE: u32 = 200;
const SHARED_PAGE_SIZE: u32 = 100;
const RUNS_PAGE_SIZE: u32 = 20;

client_methods! {
    pub async fn workflows(&self, after: Option<&str>) -> WorkflowPage =>
        self.workflow_page("/v1/workflows", OWNED_PAGE_SIZE, after, false).await;
    pub async fn shared_workflows(&self, after: Option<&str>) -> WorkflowPage =>
        self.workflow_page("/v1/workflows/shared", SHARED_PAGE_SIZE, after, true).await;
    async fn workflow_page(&self, path: &str, limit: u32, after: Option<&str>, shared: bool) -> WorkflowPage =>
        self.get_decoded(path, &cursor_query(limit, after), |v| if shared { WorkflowPage::from_shared_value(v) } else { WorkflowPage::from_owned_value(v) }).await;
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
}

#[cfg(test)]
#[path = "workflows_tests.rs"]
mod tests;
