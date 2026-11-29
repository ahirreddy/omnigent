//! A pull request change goes through the session's selected route and is sent once.

use serde_json::Value;

use super::requests::acknowledgement;
use super::workspace_connect::SERVICE;
use super::workspace_pull_requests::{github_path, method_missing};
use super::{ClientCore, SessionError, lock};
use crate::http::{HttpHeader, HttpTransport};

fn write_method(resource: &str) -> Option<&'static str> {
    Some(match resource {
        "publication/upload" => "UploadAttachment",
        "publication/auto-merge" => "EnableAutoMerge",
        "publication/resolve" => "SetReviewThreadResolved",
        "publication/edit" => "EditComment",
        "publication/delete" => "DeleteComment",
        "publication/react" => "AddReaction",
        "publication/unreact" => "RemoveReaction",
        "publication/review" => "SubmitReview",
        "publication/verdict" => "SubmitReviewVerdict",
        "merge-queue/add" => "EnqueuePullRequest",
        "merge-queue/remove" => "DequeuePullRequest",
        "lifecycle/state" => "SetPullRequestState",
        "lifecycle/draft" => "SetPullRequestDraft",
        "pending-review/start" => "StartPendingReview",
        "pending-review/submit" => "SubmitPendingReview",
        "pending-review/discard" => "DiscardPendingReview",
        "pending-review/add" => "AddPendingReviewComment",
        "pending-review/edit" => "UpdatePendingReviewComment",
        "pending-review/delete" => "DeletePendingReviewComment",
        "labels" => "UpdateLabels",
        "reviewers" => "UpdateReviewers",
        "merge" => "MergePullRequest",
        "merge-as" => "MergePullRequestAsAccount",
        "preferences" => "SetPullRequestAccount",
        "disable-auto-merge" => "DisableAutoMerge",
        "comments" => "CreateComment",
        "details" => "UpdatePullRequestDetails",
        "review-threads" => "CreateReviewThread",
        _ if reply_thread(resource).is_some() => "ReplyToReviewThread",
        _ => return None,
    })
}

fn reply_thread(resource: &str) -> Option<&str> {
    resource
        .strip_prefix("review-threads/")?
        .strip_suffix("/replies")
}

fn write_body(resource: &str, original: &Value) -> Value {
    let mut body = original.clone();
    if let Some(fields) = body.as_object_mut() {
        if let Some(head) = fields.remove("expected_head") {
            fields.insert("expected_head_oid".to_owned(), head);
        }
        if let Some(thread) = reply_thread(resource) {
            fields.insert("thread_id".to_owned(), thread.into());
        }
    }
    body
}

fn confirmed(method: &str, request: &Value, payload: &Value) -> bool {
    match method {
        "UploadAttachment" => confirmed_attachment(request, payload),
        "EnableAutoMerge"
        | "SetReviewThreadResolved"
        | "EditComment"
        | "DeleteComment"
        | "AddReaction"
        | "RemoveReaction"
        | "SubmitReview"
        | "SubmitReviewVerdict" => {
            super::pull_request_publication::confirmed(method, request, payload)
        }
        "EnqueuePullRequest" | "DequeuePullRequest" => {
            super::pull_request_queue::confirmed(method, request, payload)
        }
        "SetPullRequestState" => {
            payload["object"] == "session.github.pr_state"
                && request["pr_url"] == payload["pr_url"]
                && request["state"]
                    .as_str()
                    .zip(payload["state"].as_str())
                    .is_some_and(|(wanted, got)| wanted.eq_ignore_ascii_case(got))
        }
        "SetPullRequestDraft" => {
            payload["object"] == "session.github.pr_draft"
                && request["pr_url"] == payload["pr_url"]
                && request["draft"] == payload["is_draft"]
        }
        "StartPendingReview"
        | "SubmitPendingReview"
        | "DiscardPendingReview"
        | "AddPendingReviewComment"
        | "UpdatePendingReviewComment"
        | "DeletePendingReviewComment" => {
            super::pending_pull_request_review::confirmed(method, request, payload)
        }
        "UpdateLabels" => payload["labels"].is_array(),
        "UpdateReviewers" => payload["reviewers"].is_array(),
        "CreateComment" | "ReplyToReviewThread" => payload["comment"].is_object(),
        "UpdatePullRequestDetails" => payload["title"].is_string(),
        "CreateReviewThread" => payload["thread"].is_object(),
        "SetPullRequestAccount" => payload["available"].is_boolean(),
        "MergePullRequest" | "MergePullRequestAsAccount" | "DisableAutoMerge" => request["pr_url"]
            .as_str()
            .is_some_and(|url| payload["pr_url"].as_str() == Some(url)),
        _ => false,
    }
}

fn confirmed_attachment(request: &Value, payload: &Value) -> bool {
    let Some(pr) = request["pr_url"]
        .as_str()
        .and_then(|s| url::Url::parse(s).ok())
    else {
        return false;
    };
    let Some(asset) = payload["url"]
        .as_str()
        .and_then(|s| url::Url::parse(s).ok())
    else {
        return false;
    };
    let id = asset
        .path()
        .strip_prefix("/user-attachments/assets/")
        .unwrap_or_default();
    payload["object"] == "session.github.pr_attachment"
        && asset.origin() == pr.origin()
        && asset.scheme() == "https"
        && asset.username().is_empty()
        && asset.password().is_none()
        && asset.query().is_none()
        && asset.fragment().is_none()
        && !id.is_empty()
        && id.bytes().all(|c| c.is_ascii_hexdigit() || c == b'-')
        && payload["name"].as_str().is_some_and(|s| !s.is_empty())
        && payload["content_type"]
            .as_str()
            .is_some_and(|s| s.starts_with("image/") || s.starts_with("video/"))
}

impl<T: HttpTransport> ClientCore<T> {
    /// Sends a validated native PR edit through the chosen host route, retaining classic support.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub(super) async fn write_pull_request_resource(
        &self,
        path: &str,
        body: &Value,
    ) -> Result<Value, SessionError> {
        let epoch = lock(&self.state).epoch;
        self.write_pull_request_resource_at_epoch(path, body, epoch)
            .await
    }

    /// Pins the write to the connection that selected its transport.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub(super) async fn write_pull_request_resource_at_epoch(
        &self,
        path: &str,
        body: &Value,
        epoch: u64,
    ) -> Result<Value, SessionError> {
        let Some((session, resource)) = github_path(path) else {
            return Err(SessionError::InvalidInput {
                reason: "Unknown pull request resource.".to_owned(),
            });
        };
        let Some(method) = write_method(resource) else {
            return Err(SessionError::InvalidInput {
                reason: "Unknown pull request change.".to_owned(),
            });
        };
        let served = self.served_pr_method(session, method).await?;
        if !served
            && (resource.starts_with("pending-review/")
                || resource.starts_with("lifecycle/")
                || resource.starts_with("merge-queue/")
                || resource.starts_with("publication/"))
        {
            return Err(method_missing(method));
        }
        let (target, body) = if served {
            (
                format!("/v1/sessions/{session}/workspace/{SERVICE}/{method}"),
                write_body(resource, body),
            )
        } else {
            (path.to_owned(), body.clone())
        };
        let mut prepared = self.prepare("POST", &target, &[], Some(&body))?;
        if prepared.epoch != epoch {
            return Err(SessionError::NotConnected);
        }
        if served {
            prepared
                .request
                .headers
                .push(HttpHeader::new("Connect-Protocol-Version", "1"));
        }
        let answer = acknowledgement(&target, &self.write(prepared).await?)?;
        if !served {
            return Ok(answer);
        }
        if method == "EnableAutoMerge"
            && let Some(error) = answer
                .get("payload")
                .and_then(|payload| super::pull_request_publication::auto_refusal(&body, payload))
        {
            return Err(error);
        }
        answer
            .get("payload")
            .filter(|payload| confirmed(method, &body, payload))
            .cloned()
            .ok_or_else(|| SessionError::DeliveryUncertain {
                detail: format!("{method} did not confirm the requested change."),
            })
    }
}
