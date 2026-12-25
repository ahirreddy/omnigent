use std::collections::{BTreeMap, BTreeSet};

use serde_json::{Map, Value};

use super::requests::{malformed_detail, rejected, validate_identifier};
use super::{SessionError, lock};

const PAGE_READS: [&str; 6] = [
    "GetPullRequest",
    "ListPullRequestFiles",
    "GetPullRequestDiff",
    "ListPullRequestCommits",
    "ListReviewThreads",
    "ListReviewThreadComments",
];
#[derive(Debug, Default)]
pub(super) struct PageRoutes {
    pub(super) enabled: bool,
    by_session: BTreeMap<String, BTreeSet<String>>,
}
fns! {
    pub(super) fn github_path(path: &str) -> Option<(&str, &str)> => {
        let (session, resource) = path.strip_prefix("/v1/sessions/")?.split_once("/resources/github")?;
        (!session.is_empty() && !session.contains('/')).then_some((session, resource.strip_prefix('/').unwrap_or(resource)))
    };
    fn read_method(resource: &str) -> Option<&'static str> => crate::macros::str_table! { resource;
        "" => "GetPullRequest", "changes" => "ListPullRequestFiles", "stack" => "GetPullRequestStack",
        "native-stack" => "GetPullRequestNativeStack", "pending-review" => "GetPendingReview",
        "diff" => "GetPullRequestDiff", "commits" => "ListPullRequestCommits", "commit-diff" => "GetCommitDiff",
        "compare-diff" => "ComparePullRequestRange", "review-threads" => "ListReviewThreads",
        "labels" => "ListLabels", "reviewers" => "ListReviewerCandidates",
        "merge-options" => "GetMergeOptions", "merge-queue" => "GetMergeQueue",
    }.or_else(|| thread_id(resource).map(|_| "ListReviewThreadComments"));
    fn thread_id(resource: &str) -> Option<&str> => resource.strip_prefix("review-threads/")?.strip_suffix("/comments");
    fn resource_request(resource: &str, segments: &[&str], query: &[(&str, String)]) -> Value => {
        let mut body: Map<String, Value> = query.iter().map(|(k, v)| {
            (match *k { "after" => "page_token", "q" => "text", k => k }.to_owned(), Value::String(v.clone()))
        }).collect();
        if !segments.is_empty() { body.insert("path".to_owned(), Value::String(segments.join("/"))); }
        if let Some(id) = thread_id(resource) { body.insert("thread_id".to_owned(), Value::String(id.to_owned())); }
        Value::Object(body)
    };
    pub(super) fn method_missing(method: &str) -> SessionError =>
        rejected(501, format!("This session’s host does not offer {method} to this account."));
}
client_methods! {
    pub async fn pull_request_host_methods(&self, session: &str) -> Vec<String> => {
        validate_identifier(session)?;
        let epoch = {
            let state = lock(&self.state);
            if !state.workspace_pull_requests.enabled { return Ok(Vec::new()); }
            state.epoch
        };
        let served = self.workspace_capabilities(session, Some(epoch)).await?;
        let offered = if PAGE_READS.iter().all(|n| served.contains(*n)) { served } else { BTreeSet::new() };
        let mut state = lock(&self.state);
        if state.epoch != epoch { return Err(SessionError::NotConnected); }
        let answer = offered.iter().cloned().collect();
        state.workspace_pull_requests.by_session.insert(session.to_owned(), offered);
        Ok(answer)
    };
    pub(super) async fn served_pr_method(&self, session: &str, method: &str) -> bool => {
        let check = |empty: bool, has: bool| if empty { Ok(false) } else if has { Ok(true) } else { Err(method_missing(method)) };
        {
            let state = lock(&self.state);
            let routes = &state.workspace_pull_requests;
            if !routes.enabled { return Ok(false); }
            if let Some(methods) = routes.by_session.get(session) { return check(methods.is_empty(), methods.contains(method)); }
        }
        let methods = self.pull_request_host_methods(session).await?;
        check(methods.is_empty(), methods.iter().any(|n| n == method))
    };
    pub(super) async fn read_host_pull_request_resource(&self, path: &str, segments: &[&str], query: &[(&str, String)]) -> Option<Value> => {
        let Some((session, resource)) = github_path(path) else { return Ok(None); };
        let Some(method) = read_method(resource) else { return Ok(None); };
        self.read_served_pull_request(session, method, &resource_request(resource, segments, query)).await
    };
    pub(super) async fn read_served_pull_request(&self, session: &str, method: &str, body: &Value) -> Option<Value> => {
        validate_identifier(session)?;
        let epoch = lock(&self.state).epoch;
        if !self.served_pr_method(session, method).await? { return Ok(None); }
        let answer = self.workspace_unary_read_at_epoch(session, method, body, epoch).await?;
        let payload = answer.get("payload").filter(|v| v.is_object()).ok_or_else(|| malformed_detail(format!("{method}: missing payload")))?;
        if method == "ComparePullRequestRange"
            && ((!payload["patch"].is_string() && !payload["unavailable_reason"].is_string())
                || payload.get("head_sha").is_some_and(|s| s != &body["head_sha"])
                || payload.get("pr_url").is_some_and(|u| u != &body["pr_url"]))
        {
            return Err(malformed_detail("The comparison didn't match the selected pull request and revision."));
        }
        Ok(Some(payload.clone()))
    };
}
