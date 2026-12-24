//! Membership and confirmed changes to a pull request's provider merge queue.

use serde::Deserialize;
use serde_json::{Value, json};

use super::pull_request_detail::{github_resource, pr_query};
use super::workspace_pull_requests::method_missing;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;

/// The session host's merge queue read for one pull request.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "PullRequestMergeQueue"))]
pub struct MergeQueue {
    /// Whether the provider uses a queue for this base branch.
    pub enabled: Option<bool>,
    /// Whether this pull request currently belongs to the queue.
    pub queued: Option<bool>,
    /// One-based queue position, where known.
    pub position: Option<u64>,
    /// Provider's state for the entry.
    pub state: Option<String>,
    /// The head the host observed.
    pub head_sha: Option<String>,
}

fn parse(payload: &Value, url: &str) -> Option<MergeQueue> {
    if payload["object"] != "session.github.merge_queue" || payload["pr_url"].as_str() != Some(url)
    {
        return None;
    }
    let mut queue: MergeQueue = serde_json::from_value(payload.clone()).ok()?;
    if queue.queued != Some(true) {
        queue.position = None;
        queue.state = None;
    }
    queue.position = queue.position.filter(|position| *position > 0);
    Some(queue)
}

pub(super) fn confirmed(method: &str, request: &Value, payload: &Value) -> bool {
    let Some(queue) = request["pr_url"]
        .as_str()
        .and_then(|url| parse(payload, url))
    else {
        return false;
    };
    match method {
        "EnqueuePullRequest" => {
            queue.queued == Some(true)
                && queue
                    .head_sha
                    .as_deref()
                    .is_some_and(|head| request["expected_head_oid"].as_str() == Some(head))
        }
        "DequeuePullRequest" => queue.queued == Some(false),
        _ => false,
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Reads merge queue membership for a PR on a host advertising the service.
    ///
    /// # Errors
    ///
    /// Returns the host error or an invalid membership response.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn pull_request_merge_queue(
        &self,
        session: &str,
        url: &str,
    ) -> Result<MergeQueue, SessionError> {
        let path = github_resource(session, "merge-queue")?;
        let value = self
            .read_host_pull_request_resource(&path, &[], &pr_query(Some(url)))
            .await?
            .ok_or_else(|| method_missing("GetMergeQueue"))?;
        parse(&value, url).ok_or_else(|| SessionError::MalformedResponse {
            detail: "The host returned an unreadable merge queue.".into(),
        })
    }

    /// Adds the displayed head to the merge queue, or removes the PR when no head is provided.
    ///
    /// # Errors
    ///
    /// Returns the provider refusal or an uncertain result when membership was not confirmed.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn change_pull_request_queue(
        &self,
        session: &str,
        url: &str,
        enqueue_head: Option<&str>,
    ) -> Result<MergeQueue, SessionError> {
        let (route, request) = match enqueue_head {
            Some("") => {
                return Err(SessionError::InvalidInput {
                    reason: "A pull request head is required.".into(),
                });
            }
            Some(head) => (
                "merge-queue/add",
                json!({"pr_url":url, "expected_head_oid":head}),
            ),
            None => ("merge-queue/remove", json!({"pr_url":url})),
        };
        let path = github_resource(session, route)?;
        let answer = self.write_pull_request_resource(&path, &request).await?;
        parse(&answer, url).ok_or_else(|| SessionError::DeliveryUncertain {
            detail: "The host did not confirm this merge queue change.".into(),
        })
    }
}
