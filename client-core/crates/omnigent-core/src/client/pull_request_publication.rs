//! Host-authorized changes to published comments, reviews and automatic merging.

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};
use sha2::{Digest, Sha256};

use super::pending_pull_request_review::Event;
use super::pull_request_detail::github_resource;
use super::pull_request_detail::reviews::review_comment_problem;
use super::pull_request_edits::MergeMethod;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;

const REACTIONS: [&str; 8] = [
    "THUMBS_UP",
    "THUMBS_DOWN",
    "LAUGH",
    "HOORAY",
    "CONFUSED",
    "HEART",
    "ROCKET",
    "EYES",
];

/// A published comment's reaction counts and the viewer's own choice.
#[derive(Clone, Debug, Eq, PartialEq, Hash, Deserialize, Serialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "PublishedReaction"))]
pub struct Reaction {
    /// Provider reaction name.
    pub content: String,
    /// Number of people reacting.
    pub count: u64,
    /// True when the host says the signed-in account reacted.
    pub viewer_reacted: Option<bool>,
}

/// The host's exact comment ID and explicit viewer rights. Missing rights never grant an edit.
#[derive(Clone, Debug, Eq, PartialEq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct CommentPublication {
    /// Numeric provider ID for edits, reactions and deletion.
    pub number: u64,
    /// The host confirms the viewer authored and can edit the comment.
    pub can_edit: bool,
    /// The host confirms the viewer authored and can delete the comment.
    pub can_delete: bool,
    /// The viewer may react and the provider reported the reaction set.
    pub can_react: bool,
    /// Public reaction counts and the viewer's membership, when available.
    pub reactions: Vec<Reaction>,
}

impl CommentPublication {
    pub(super) fn read(object: &Map<String, Value>) -> Option<Self> {
        let number = object
            .get("database_id")?
            .as_u64()
            .filter(|n| (1..=(1_u64 << 53) - 1).contains(n))?;
        let flag = |key| object.get(key).and_then(Value::as_bool) == Some(true);
        let raw = object
            .get("reactions")
            .and_then(|value| serde_json::from_value::<Vec<Reaction>>(value.clone()).ok());
        let known = raw.filter(|values| {
            values
                .iter()
                .all(|value| REACTIONS.contains(&value.content.as_str()) && value.count > 0)
        });
        let can_react = flag("can_react")
            && known
                .as_ref()
                .is_some_and(|values| values.iter().all(|value| value.viewer_reacted.is_some()));
        Some(Self {
            number,
            can_edit: flag("viewer_did_author") && flag("can_update"),
            can_delete: flag("viewer_did_author") && flag("can_delete"),
            can_react,
            reactions: known.unwrap_or_default(),
        })
    }
}

/// Actions with provider-specific receipts and a pinned PR, revision, comment or thread.
#[derive(Clone, Copy, Debug)]
pub enum Change<'a> {
    /// Enable auto-merge when the provider allows this branch and method.
    AutoMerge(MergeMethod, &'a str),
    /// Resolve or reopen the named thread.
    Resolution(&'a str, bool),
    /// Edit a published comment only if its original body still matches.
    Edit {
        /// The comment is on a review thread.
        inline: bool,
        /// Numeric comment ID.
        number: u64,
        /// Body displayed when editing started.
        original: &'a str,
        /// Replacement Markdown.
        body: &'a str,
    },
    /// Remove a published conversation or inline comment.
    Delete(bool, u64),
    /// Set the viewer's reaction on a published comment.
    React(bool, u64, &'a str, bool),
    /// Submit an immediate review from the displayed revision.
    Review(Event, &'a str, &'a str),
}

fn invalid(reason: &str) -> SessionError {
    SessionError::InvalidInput {
        reason: reason.to_owned(),
    }
}

impl Change<'_> {
    fn request(&self, url: &str) -> Result<(&'static str, Value), SessionError> {
        let kind = |inline: bool| if inline { "review" } else { "issue" };
        let result = match self {
            Self::AutoMerge(method, head) if !head.trim().is_empty() => (
                "auto-merge",
                json!({"pull_requests":[{"pr_url":url,"merge_method":method.wire(),"expected_head_oid":head}]}),
            ),
            Self::Resolution(thread, resolved) if !thread.trim().is_empty() => (
                "resolve",
                json!({"pr_url":url,"thread_id":thread,"resolved":resolved}),
            ),
            Self::Edit {
                inline,
                number,
                original,
                body,
            } if *number > 0 && !body.trim().is_empty() => {
                if let Some(problem) = review_comment_problem(body) {
                    return Err(invalid(&problem));
                }
                (
                    "edit",
                    json!({"pr_url":url,"kind":kind(*inline),"comment_id":number.to_string(),"body":body,"expected_body_sha256":format!("{:x}",Sha256::digest(original.as_bytes()))}),
                )
            }
            Self::Delete(inline, number) if *number > 0 => (
                "delete",
                json!({"pr_url":url,"kind":kind(*inline),"comment_id":number.to_string()}),
            ),
            Self::React(inline, number, content, add)
                if *number > 0 && REACTIONS.contains(content) =>
            {
                (
                    if *add { "react" } else { "unreact" },
                    json!({"pr_url":url,"kind":kind(*inline),"comment_id":number.to_string(),"content":content}),
                )
            }
            Self::Review(event, head, body)
                if !head.trim().is_empty()
                    && (!body.trim().is_empty() || matches!(event, Event::Approve)) =>
            {
                if !body.is_empty()
                    && let Some(problem) = review_comment_problem(body)
                {
                    return Err(invalid(&problem));
                }
                (
                    if matches!(event, Event::Comment) {
                        "review"
                    } else {
                        "verdict"
                    },
                    json!({"pr_url":url,"commit_oid":head,"body":body,"event":event.wire()}),
                )
            }
            _ => {
                return Err(invalid(
                    "The selected pull request change has incomplete input.",
                ));
            }
        };
        Ok(result)
    }
}

fn auto_result<'a>(request: &Value, answer: &'a Value) -> Option<&'a Value> {
    let results = answer.get("results")?.as_array()?;
    let [only] = results.as_slice() else {
        return None;
    };
    (answer["object"] == "session.github.pr_auto_merge_batch"
        && request.pointer("/pull_requests/0/pr_url") == only.get("pr_url"))
    .then_some(only)
}

pub(super) fn auto_refusal(request: &Value, answer: &Value) -> Option<SessionError> {
    let only = auto_result(request, answer)?;
    let error = only.get("error")?.as_str()?.to_owned();
    Some(if only["unconfirmed"] == true {
        SessionError::DeliveryUncertain { detail: error }
    } else {
        SessionError::Rejected {
            status: 422,
            message: error,
        }
    })
}

pub(super) fn confirmed(method: &str, request: &Value, answer: &Value) -> bool {
    if method == "EnableAutoMerge" {
        return auto_result(request, answer).is_some_and(|only| {
            only["error"].is_null() && only["enabled_at"].as_str().is_some_and(|s| !s.is_empty())
        });
    }
    if request["pr_url"] != answer["pr_url"] {
        return false;
    }
    let same_comment = request["comment_id"]
        .as_str()
        .and_then(|id| id.parse::<u64>().ok())
        .is_some_and(|id| answer["comment_id"].as_u64() == Some(id));
    match method {
        "SetReviewThreadResolved" => {
            answer["object"] == "session.github.review_thread_resolution"
                && request["thread_id"] == answer["thread_id"]
                && request["resolved"] == answer["resolved"]
        }
        "EditComment" => {
            same_comment
                && answer["object"] == "session.github.comment_edit"
                && request["body"] == answer["body"]
        }
        "DeleteComment" => same_comment && answer["object"] == "session.github.comment_deleted",
        "AddReaction" | "RemoveReaction" => {
            same_comment
                && answer["object"] == "session.github.reaction"
                && answer["content"] == request["content"]
                && answer["reacted"] == (method == "AddReaction")
        }
        "SubmitReview" | "SubmitReviewVerdict" => {
            let review = &answer["review"];
            let wanted = match request["event"].as_str() {
                Some("COMMENT") => "COMMENTED",
                Some("APPROVE") => "APPROVED",
                Some("REQUEST_CHANGES") => "CHANGES_REQUESTED",
                _ => return false,
            };
            answer["object"] == "session.github.pr_review"
                && review["id"].as_str().is_some_and(|id| !id.is_empty())
                && review["commit_oid"] == request["commit_oid"]
                && review["body"] == request["body"]
                && review["state"] == wanted
        }
        _ => false,
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Sends exactly one published PR operation to the scope in which it was offered.
    ///
    /// # Errors
    ///
    /// Reports lack of permission, refused or invalid input, and uncertain delivery distinctly.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn publish_pull_request_change(
        &self,
        session: &str,
        url: &str,
        change: Change<'_>,
    ) -> Result<(), SessionError> {
        let (name, request) = change.request(url)?;
        let path = github_resource(session, &format!("publication/{name}"))?;
        self.write_pull_request_resource(&path, &request)
            .await
            .map(|_| ())
    }
}
