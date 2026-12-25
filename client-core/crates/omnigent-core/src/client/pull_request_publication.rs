//! Host-authorized changes to published comments, reviews and automatic merging.

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};
use sha2::{Digest, Sha256};

use super::pending_pull_request_review::Event;
use super::pull_request_detail::github_resource;
use super::pull_request_detail::reviews::review_comment_problem;
use super::pull_request_edits::MergeMethod;
use super::requests::{invalid_input, rejected, uncertain};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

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

pub_structs! {
    #[derive(Clone, Debug, Eq, PartialEq, Hash, Deserialize, Serialize)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "PublishedReaction"))] pub struct Reaction => "Published comment reaction count and viewer state." {
        pub content: String, pub count: u64, pub viewer_reacted: Option<bool>,
    }
    #[derive(Clone, Debug, Eq, PartialEq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct CommentPublication => "Provider comment ID, viewer rights, and reactions." {
        pub number: u64, pub can_edit: bool, pub can_delete: bool,
        pub can_react: bool, pub reactions: Vec<Reaction>,
    }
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

/// Published PR operation pinned to a PR, revision, comment, or thread.
#[derive(Clone, Copy, Debug)]
pub enum Change<'a> {
    AutoMerge(MergeMethod, &'a str),
    Resolution(&'a str, bool),
    Edit {
        inline: bool,
        number: u64,
        original: &'a str,
        body: &'a str,
    },
    Delete(bool, u64),
    React(bool, u64, &'a str, bool),
    Review(Event, &'a str, &'a str),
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
                    return Err(invalid_input(problem));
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
                    return Err(invalid_input(problem));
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
                return Err(invalid_input(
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
        uncertain(error)
    } else {
        rejected(422, error)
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
            let Some(wanted) = Event::submitted_state(request["event"].as_str()) else {
                return false;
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
