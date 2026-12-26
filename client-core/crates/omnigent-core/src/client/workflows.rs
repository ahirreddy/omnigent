use super::requests::cursor_query;
use crate::workflows::WorkflowPage;

const OWNED_PAGE_SIZE: u32 = 200;
const SHARED_PAGE_SIZE: u32 = 100;

client_methods! {
    pub async fn workflows(&self, after: Option<&str>) -> WorkflowPage =>
        self.workflow_page("/v1/workflows", OWNED_PAGE_SIZE, after, false).await;
    pub async fn shared_workflows(&self, after: Option<&str>) -> WorkflowPage =>
        self.workflow_page("/v1/workflows/shared", SHARED_PAGE_SIZE, after, true).await;
    async fn workflow_page(&self, path: &str, limit: u32, after: Option<&str>, shared: bool) -> WorkflowPage =>
        self.get_decoded(path, &cursor_query(limit, after), |v| if shared { WorkflowPage::from_shared_value(v) } else { WorkflowPage::from_owned_value(v) }).await;
}

#[cfg(test)]
#[path = "workflows_tests.rs"]
mod tests;
