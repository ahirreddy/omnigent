//! Membership and confirmed changes to a pull request's provider merge queue.

use serde::Deserialize;
use serde_json::{Value, json};

use super::pull_request_detail::{github_resource, pr_query};
use super::requests::{invalid_input, malformed_detail, uncertain};
use super::workspace_pull_requests::method_missing;

client_records! {
    [Clone, PartialEq, Eq, Deserialize] uniffi("PullRequestMergeQueue") pub struct MergeQueue {
        enabled: Option<bool>, queued: Option<bool>, position: Option<u64>,
        state: Option<String>, head_sha: Option<String>,
    }
}

fns! {
    fn parse(payload: &Value, url: &str) -> Option<MergeQueue> => {
        if payload["object"] != "session.github.merge_queue" || payload["pr_url"].as_str() != Some(url) { return None; }
        let mut queue: MergeQueue = serde_json::from_value(payload.clone()).ok()?;
        if queue.queued != Some(true) { (queue.position, queue.state) = (None, None); }
        queue.position = queue.position.filter(|p| *p > 0);
        Some(queue)
    };
    pub(super) fn confirmed(method: &str, request: &Value, payload: &Value) -> bool => {
        let Some(queue) = request["pr_url"].as_str().and_then(|u| parse(payload, u)) else { return false; };
        match method {
            "EnqueuePullRequest" => queue.queued == Some(true) && queue.head_sha.as_deref().is_some_and(|h| request["expected_head_oid"].as_str() == Some(h)),
            "DequeuePullRequest" => queue.queued == Some(false),
            _ => false,
        }
    };
}

client_methods! {
    pub async fn pull_request_merge_queue(&self, session: &str, url: &str) -> MergeQueue => {
        let path = github_resource(session, "merge-queue")?;
        let value = self.read_host_pull_request_resource(&path, &[], &pr_query(Some(url))).await?.ok_or_else(|| method_missing("GetMergeQueue"))?;
        parse(&value, url).ok_or_else(|| malformed_detail("The host returned an unreadable merge queue."))
    };
    pub async fn change_pull_request_queue(&self, session: &str, url: &str, enqueue_head: Option<&str>) -> MergeQueue => {
        let (route, request) = match enqueue_head {
            Some("") => return Err(invalid_input("A pull request head is required.")),
            Some(head) => ("merge-queue/add", json!({"pr_url": url, "expected_head_oid": head})),
            None => ("merge-queue/remove", json!({"pr_url": url})),
        };
        let answer = self.write_pull_request_resource(&github_resource(session, route)?, &request).await?;
        parse(&answer, url).ok_or_else(|| uncertain("The host did not confirm this merge queue change."))
    };
}
