//! Pull request reads over the session's capability-filtered Connect endpoint.

use std::collections::{BTreeMap, BTreeSet};

use serde_json::{Map, Value, json};

use super::requests::validate_identifier;
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;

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

pub(super) fn github_path(path: &str) -> Option<(&str, &str)> {
    let (session, resource) = path
        .strip_prefix("/v1/sessions/")?
        .split_once("/resources/github")?;
    if session.is_empty() || session.contains('/') {
        return None;
    }
    Some((session, resource.strip_prefix('/').unwrap_or(resource)))
}

fn read_method(resource: &str) -> Option<&'static str> {
    Some(match resource {
        "" => "GetPullRequest",
        "changes" => "ListPullRequestFiles",
        "stack" => "GetPullRequestStack",
        "native-stack" => "GetPullRequestNativeStack",
        "pending-review" => "GetPendingReview",
        "diff" => "GetPullRequestDiff",
        "commits" => "ListPullRequestCommits",
        "commit-diff" => "GetCommitDiff",
        "compare-diff" => "ComparePullRequestRange",
        "review-threads" => "ListReviewThreads",
        "labels" => "ListLabels",
        "reviewers" => "ListReviewerCandidates",
        "merge-options" => "GetMergeOptions",
        "merge-queue" => "GetMergeQueue",
        _ if thread_id(resource).is_some() => "ListReviewThreadComments",
        _ => return None,
    })
}

fn thread_id(resource: &str) -> Option<&str> {
    resource
        .strip_prefix("review-threads/")?
        .strip_suffix("/comments")
}

fn resource_request(resource: &str, segments: &[&str], query: &[(&str, String)]) -> Value {
    let mut body: Map<String, Value> = query
        .iter()
        .map(|(key, value)| {
            let field = match *key {
                "after" => "page_token",
                "q" => "text",
                key => key,
            };
            (field.to_owned(), Value::String(value.clone()))
        })
        .collect();
    if !segments.is_empty() {
        body.insert("path".to_owned(), Value::String(segments.join("/")));
    }
    if let Some(id) = thread_id(resource) {
        body.insert("thread_id".to_owned(), Value::String(id.to_owned()));
    }
    Value::Object(body)
}

pub(super) fn method_missing(method: &str) -> SessionError {
    SessionError::Rejected {
        status: 501,
        message: format!("This session’s host does not offer {method} to this account."),
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Refresh the methods granted to this account on the session's host. An old host uses
    /// the classic page. A transport failure leaves the previous decision in place.
    ///
    /// # Errors
    ///
    /// Returns the connection or host error if the advertised capabilities could not be read.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn pull_request_host_methods(
        &self,
        session: &str,
    ) -> Result<Vec<String>, SessionError> {
        validate_identifier(session)?;
        let epoch = {
            let state = lock(&self.state);
            if !state.workspace_pull_requests.enabled {
                return Ok(Vec::new());
            }
            state.epoch
        };
        let result = self
            .workspace_unary_read_at_epoch(session, "GetCapabilities", &json!({}), epoch)
            .await;
        let served = match result {
            Ok(value) => {
                let values = value
                    .get("capabilities")
                    .cloned()
                    .unwrap_or_else(|| json!([]));
                serde_json::from_value::<BTreeSet<String>>(values).map_err(|error| {
                    SessionError::MalformedResponse {
                        detail: format!("GetCapabilities: {error}"),
                    }
                })?
            }
            Err(SessionError::HttpStatus { status: 404 | 501 }) => BTreeSet::new(),
            Err(error) => return Err(error),
        };
        let offered = if PAGE_READS.iter().all(|name| served.contains(*name)) {
            served
        } else {
            BTreeSet::new()
        };
        let mut state = lock(&self.state);
        if state.epoch != epoch {
            return Err(SessionError::NotConnected);
        }
        let answer = offered.iter().cloned().collect();
        state
            .workspace_pull_requests
            .by_session
            .insert(session.to_owned(), offered);
        Ok(answer)
    }

    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub(super) async fn served_pr_method(
        &self,
        session: &str,
        method: &str,
    ) -> Result<bool, SessionError> {
        {
            let state = lock(&self.state);
            let routes = &state.workspace_pull_requests;
            if !routes.enabled {
                return Ok(false);
            }
            if let Some(methods) = routes.by_session.get(session) {
                return if methods.is_empty() {
                    Ok(false)
                } else if methods.contains(method) {
                    Ok(true)
                } else {
                    Err(method_missing(method))
                };
            }
        }
        let methods = self.pull_request_host_methods(session).await?;
        if methods.is_empty() {
            Ok(false)
        } else if methods.iter().any(|name| name == method) {
            Ok(true)
        } else {
            Err(method_missing(method))
        }
    }

    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub(super) async fn read_host_pull_request_resource(
        &self,
        path: &str,
        segments: &[&str],
        query: &[(&str, String)],
    ) -> Result<Option<Value>, SessionError> {
        let Some((session, resource)) = github_path(path) else {
            return Ok(None);
        };
        let Some(method) = read_method(resource) else {
            return Ok(None);
        };
        self.read_served_pull_request(
            session,
            method,
            &resource_request(resource, segments, query),
        )
        .await
    }

    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub(super) async fn read_served_pull_request(
        &self,
        session: &str,
        method: &str,
        body: &Value,
    ) -> Result<Option<Value>, SessionError> {
        validate_identifier(session)?;
        let epoch = lock(&self.state).epoch;
        if !self.served_pr_method(session, method).await? {
            return Ok(None);
        }
        let answer = self
            .workspace_unary_read_at_epoch(session, method, body, epoch)
            .await?;
        let payload = answer
            .get("payload")
            .filter(|value| value.is_object())
            .ok_or_else(|| SessionError::MalformedResponse {
                detail: format!("{method}: missing payload"),
            })?;
        if method == "ComparePullRequestRange"
            && ((!payload["patch"].is_string() && !payload["unavailable_reason"].is_string())
                || payload
                    .get("head_sha")
                    .is_some_and(|sha| sha != &body["head_sha"])
                || payload
                    .get("pr_url")
                    .is_some_and(|url| url != &body["pr_url"]))
        {
            return Err(SessionError::MalformedResponse {
                detail: "The comparison didn't match the selected pull request and revision."
                    .into(),
            });
        }
        Ok(Some(payload.clone()))
    }
}
