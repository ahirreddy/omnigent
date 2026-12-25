//! The viewer's pending pull request review on the session's host.

use std::collections::HashSet;

use serde::Deserialize;
use serde_json::{Value, json};

use super::SessionError;
use super::pull_request_detail::{github_resource, pr_query};
use super::requests::malformed_detail;
use super::workspace_pull_requests::method_missing;
use crate::macros::enum_table;

client_records! {
    [Clone, Deserialize, PartialEq, Eq] uniffi("PendingReviewDraft") pub struct Draft {
        id: String, body: String, path: Option<String>, line: Option<u32>,
        #[serde(default)] can_update: bool, #[serde(default)] can_delete: bool,
    }
    [Clone, Deserialize, PartialEq, Eq] uniffi("PendingReviewSummary") pub struct Review {
        id: String, body: String, commit_oid: Option<String>, comment_count: u32, read_count: u32,
    }
    [Clone, PartialEq, Eq] uniffi("PendingReviewPage") pub struct Page {
        head_sha: String, review: Option<Review>, drafts: Vec<Draft>, complete: bool,
    }
}
#[derive(Deserialize)]
struct Thread {
    path: String,
    line: Option<u32>,
    comments: Drafts,
}
#[derive(Deserialize)]
struct Drafts {
    data: Vec<Draft>,
}
#[derive(Deserialize)]
struct Read {
    head_sha: String,
    review: Option<Review>,
    threads: Vec<Thread>,
    unplaced: Vec<Draft>,
    complete: bool,
}
client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "PendingReviewChange"))]
    pub enum Change {
        Start { commit: String },
        Submit { review: String, commit: String, event: Event, body: String },
        Discard { review: String },
        Add { review: String, head: String, anchor: super::pull_request_detail::reviews::ReviewAnchor, body: String },
        Reply { review: String, head: String, thread: String, body: String },
        Edit { review: String, comment: String, digest: String, body: String },
        Delete { review: String, comment: String },
    }
    #[derive(Debug, Copy, Clone, PartialEq, Eq)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "PendingReviewEvent"))]
    pub enum Event { Comment, Approve, RequestChanges }
}
enum_table! {
    impl Event;
    pub(super) const fn wire;
    { Comment => "COMMENT", Approve => "APPROVE", RequestChanges => "REQUEST_CHANGES" }
}
impl_fns! {
    Event {
        pub(super) fn submitted_state(wire: Option<&str>) -> Option<&'static str> => match wire {
            Some("COMMENT") => Some("COMMENTED"), Some("APPROVE") => Some("APPROVED"),
            Some("REQUEST_CHANGES") => Some("CHANGES_REQUESTED"), _ => None,
        };
    }
    Change {
        fn request(&self, url: &str) -> (&'static str, Value) => match self {
            Self::Start { commit } => ("start", json!({"pr_url":url,"commit_oid":commit})),
            Self::Submit { review, commit, event, body } =>
                ("submit", json!({"pr_url":url,"pending_review_id":review,"commit_oid":commit,"event":event.wire(),"body":body})),
            Self::Discard { review } => ("discard", json!({"pr_url":url,"pending_review_id":review})),
            Self::Add { review, head, anchor, body } => ("add", json!({"pr_url":url,"pending_review_id":review,"expected_head_oid":head,"body":body,"anchor":{"path":anchor.path,"side":anchor.side.wire(),"line":anchor.line,"start_line":anchor.start_line,"head_sha":anchor.head_sha,"base_sha":anchor.base_sha}})),
            Self::Reply { review, head, thread, body } =>
                ("add", json!({"pr_url":url,"pending_review_id":review,"expected_head_oid":head,"in_reply_to_thread_id":thread,"body":body})),
            Self::Edit { review, comment, digest, body } =>
                ("edit", json!({"pr_url":url,"pending_review_id":review,"comment_node_id":comment,"expected_body_sha256":digest,"body":body})),
            Self::Delete { review, comment } => ("delete", json!({"pr_url":url,"pending_review_id":review,"comment_node_id":comment})),
        };
    }
}
fns! {
    fn malformed() -> SessionError => malformed_detail("The host returned an unreadable pending review.");
    fn page(payload: Value) -> Result<Page, SessionError> => {
        if payload.get("object").and_then(Value::as_str) != Some("session.github.pr_pending_review") || payload.get("review").is_none() {
            return Err(malformed());
        }
        let raw: Read = serde_json::from_value(payload).map_err(|_| malformed())?;
        let mut drafts = raw.unplaced;
        for thread in raw.threads {
            for mut draft in thread.comments.data {
                draft.path = Some(thread.path.clone());
                draft.line = thread.line;
                drafts.push(draft);
            }
        }
        let valid = raw.review.as_ref().map_or(raw.complete && drafts.is_empty(), |r| {
            !r.id.is_empty() && usize::try_from(r.read_count) == Ok(drafts.len())
                && r.read_count <= r.comment_count && (!raw.complete || r.read_count == r.comment_count)
        });
        let mut ids = HashSet::new();
        if !valid || raw.head_sha.is_empty() || drafts.iter().any(|d| d.id.is_empty() || !ids.insert(&d.id)) {
            return Err(malformed());
        }
        Ok(Page { head_sha: raw.head_sha, review: raw.review, drafts, complete: raw.complete })
    };
    pub(super) fn confirmed(method: &str, request: &Value, payload: &Value) -> bool => {
        if request["pr_url"] != payload["pr_url"] || !payload["pr_url"].is_string() { return false; }
        match method {
            "StartPendingReview" => payload["review_id"].as_str().is_some_and(|id| !id.is_empty()) && request["commit_oid"] == payload["commit_oid"],
            "DiscardPendingReview" => request["pending_review_id"] == payload["review_id"],
            "SubmitPendingReview" => {
                let Some(state) = Event::submitted_state(request["event"].as_str()) else { return false; };
                let review = &payload["review"];
                request["pending_review_id"] == review["id"] && request["event"] == payload["event"]
                    && payload["state"] == state && review["state"].as_str() == Some(state) && request["commit_oid"] == review["commit_oid"]
            }
            "AddPendingReviewComment" => request["pending_review_id"] == payload["review_id"] && confirms_add(request, payload),
            "DeletePendingReviewComment" => request["comment_node_id"] == payload["comment_id"],
            "UpdatePendingReviewComment" => request["comment_node_id"] == payload["comment_id"] && request["body"] == payload["body"],
            _ => false,
        }
    };
    fn confirms_add(request: &Value, payload: &Value) -> bool => {
        if let Some(thread) = request["in_reply_to_thread_id"].as_str() {
            return payload["thread_id"] == thread
                && payload.pointer("/comment/id").and_then(Value::as_str).is_some_and(|id| !id.is_empty())
                && payload.pointer("/comment/body") == request.get("body");
        }
        payload.pointer("/thread/id").and_then(Value::as_str).is_some_and(|id| !id.is_empty())
            && payload.pointer("/thread/path") == request.pointer("/anchor/path")
            && payload.pointer("/thread/comments/data").and_then(Value::as_array).is_some_and(|items| {
                items.iter().any(|d| d["id"].as_str().is_some_and(|id| !id.is_empty()) && d["body"] == request["body"])
            })
    };
}
client_methods! {
    pub async fn pending_pull_request_review(&self, session: &str, url: &str) -> Page => {
        let response = self.read_host_pull_request_resource(&github_resource(session, "pending-review")?, &[], &pr_query(Some(url))).await?;
        page(response.ok_or_else(|| method_missing("GetPendingReview"))?)
    };
    pub async fn change_pending_pull_request_review(&self, session: &str, url: &str, change: &Change) -> Option<String> => {
        let (action, body) = change.request(url);
        self.write_pull_request_resource(&github_resource(session, &format!("pending-review/{action}"))?, &body)
            .await.map(|r| r.get("review_id").and_then(Value::as_str).map(str::to_owned))
    };
}
