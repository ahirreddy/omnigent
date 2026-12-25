//! A pull request's inline review threads, read and written through the session's host.

use serde_json::{Value, json};

use super::{github_resource, pr_query};
use crate::client::json::Obj;
use crate::client::requests::{invalid_input, malformed, validate_identifier};
use crate::client::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::{enum_table, pub_structs};

/// The provider's longest comment, in Unicode scalar values (the web's `MAX_PULL_REQUEST_COMMENT_CHARACTERS`).
pub const MAX_REVIEW_COMMENT_CHARACTERS: usize = 65_536;

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ReviewSide => "Diff side a review thread anchors to." {
        Left, Right,
    }
}

enum_table! {
    impl ReviewSide;
    pub(crate) const fn wire;
    fn from_wire;
    { Left => "LEFT", Right => "RIGHT" }
}

impl ReviewSide {
    pub(crate) fn parse(value: Option<&str>) -> Option<Self> {
        value.and_then(Self::from_wire)
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewComment => "One comment of a review thread." {
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub publication: Option<crate::pull_request_publication::CommentPublication>,
        pub id: String, pub author: Option<String>, pub body: String,
        pub created_at: Option<String>, pub url: Option<String>, pub minimized: bool,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewCommentPage => "A page of a thread's comments." {
        pub comments: Vec<ReviewComment>, pub has_more: bool,
        pub next_cursor: Option<String>, pub warning: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewThread => "An inline review thread." {
        pub id: String, pub path: String, pub side: Option<ReviewSide>,
        pub line: Option<u64>, pub start_line: Option<u64>, pub start_side: Option<ReviewSide>,
        pub original_line: Option<u64>, pub original_start_line: Option<u64>,
        pub on_file: bool, pub resolved: bool, pub outdated: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub can_change_resolution: bool,
        pub can_reply: bool, pub diff_hunk: String, pub comments: ReviewCommentPage,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewThreadsPage => "A page of the PR's threads at one revision." {
        pub threads: Vec<ReviewThread>, pub has_more: bool,
        pub next_cursor: Option<String>, pub warning: Option<String>,
        pub head_sha: String, pub base_sha: String,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewAnchor => "Diff location for a new review thread." {
        pub path: String, pub side: ReviewSide, pub line: u64,
        pub start_line: Option<u64>, pub head_sha: String, pub base_sha: String,
    }
}

/// Why `body` cannot be posted as a review comment, or `None` when it can.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn review_comment_problem(body: &str) -> Option<String> {
    if body.trim().is_empty() {
        return Some("Write a comment before posting it.".to_owned());
    }
    (body.chars().count() > MAX_REVIEW_COMMENT_CHARACTERS)
        .then(|| format!("A comment can be at most {MAX_REVIEW_COMMENT_CHARACTERS} characters."))
}

fn decode_comment(obj: Obj<'_>) -> Result<ReviewComment, String> {
    decode_obj! { obj => ReviewComment {
        publication = crate::pull_request_publication::CommentPublication::read(obj.0),
        id: req_str, author: str, body: str_or, created_at: str, url: str, minimized: bool,
    }}
}

fn decode_comment_page(obj: Obj<'_>) -> Result<ReviewCommentPage, String> {
    decode_obj! { obj => ReviewCommentPage {
        comments: map_objs("data", decode_comment), has_more: bool, next_cursor: str, warning: str,
    }}
}

fn decode_thread(obj: Obj<'_>) -> Result<ReviewThread, String> {
    let comments = obj
        .obj("comments")?
        .map_or_else(|| Ok(ReviewCommentPage::default()), decode_comment_page)?;
    let resolved = obj.bool("resolved")?;
    let res_key = if resolved {
        "can_unresolve"
    } else {
        "can_resolve"
    };
    decode_obj! { obj => ReviewThread {
        can_change_resolution: bool(res_key), id: req_str, path: req_str,
        side = ReviewSide::parse(obj.str("side")?.as_deref()), line: opt_u64, start_line: opt_u64,
        start_side = ReviewSide::parse(obj.str("start_side")?.as_deref()),
        original_line: opt_u64, original_start_line: opt_u64,
        on_file = obj.str("subject_type")?.as_deref() == Some("FILE"),
        = resolved, outdated: bool, can_reply: bool, diff_hunk: str_or, = comments,
    }}
}

/// Decodes a page of threads.
pub fn decode_threads_page(value: &Value) -> Result<ReviewThreadsPage, String> {
    let obj = Obj::of(value, "review threads")?;
    decode_obj! { obj => ReviewThreadsPage {
        threads: map_objs("data", decode_thread), has_more: bool, next_cursor: str,
        warning: str, head_sha: str_or, base_sha: str_or,
    }}
}

impl<T: HttpTransport> ClientCore<T> {
    /// A page of `pr_url`'s review threads: the first, or the one after `after`'s cursor at its revision (`after` = cursor, head, base).
    pub async fn pull_request_review_threads(
        &self,
        session_id: &str,
        pr_url: &str,
        after: Option<(&str, &str, &str)>,
    ) -> Result<ReviewThreadsPage, SessionError> {
        let path = github_resource(session_id, "review-threads")?;
        let mut query = pr_query(Some(pr_url));
        if let Some((cursor, head, base)) = after {
            query.extend([
                ("after", cursor.to_owned()),
                ("head_sha", head.to_owned()),
                ("base_sha", base.to_owned()),
            ]);
        }
        let value = dispatch!(self, self.host_resource_read(&path, &query).await)?;
        decode_threads_page(&value).map_err(malformed(&path))
    }

    /// The page of `thread_id`'s comments after `cursor`.
    pub async fn review_thread_comments(
        &self,
        session_id: &str,
        pr_url: &str,
        thread_id: &str,
        cursor: &str,
    ) -> Result<ReviewCommentPage, SessionError> {
        validate_identifier(thread_id)?;
        let path = github_resource(session_id, &format!("review-threads/{thread_id}/comments"))?;
        let mut query = pr_query(Some(pr_url));
        query.push(("after", cursor.to_owned()));
        let value = dispatch!(self, self.host_resource_read(&path, &query).await)?;
        Obj::of(&value, "comments")
            .and_then(decode_comment_page)
            .map_err(malformed(&path))
    }

    async fn post_review_item<R>(
        &self,
        path: &str,
        body: &str,
        request: &Value,
        field: &str,
        decode: impl FnOnce(Obj<'_>) -> Result<R, String>,
    ) -> Result<R, SessionError> {
        if let Some(reason) = review_comment_problem(body) {
            return Err(invalid_input(reason));
        }
        let value = dispatch!(self, self.write_pull_request_resource(path, request).await)?;
        Obj::of(&value, field)
            .and_then(|obj| {
                obj.obj(field)?
                    .ok_or_else(|| format!("`{field}` is missing"))
            })
            .and_then(decode)
            .map_err(malformed(path))
    }

    /// Replies to `thread_id`; answers the reply as the provider stored it.
    pub async fn reply_to_review_thread(
        &self,
        session_id: &str,
        pr_url: &str,
        thread_id: &str,
        body: &str,
    ) -> Result<ReviewComment, SessionError> {
        validate_identifier(thread_id)?;
        let path = github_resource(session_id, &format!("review-threads/{thread_id}/replies"))?;
        self.post_review_item(
            &path,
            body,
            &json!({"pr_url": pr_url, "body": body}),
            "comment",
            decode_comment,
        )
        .await
    }

    /// Starts a review thread at `anchor`; answers the thread as the provider stored it.
    pub async fn create_review_thread(
        &self,
        session_id: &str,
        pr_url: &str,
        body: &str,
        anchor: &ReviewAnchor,
    ) -> Result<ReviewThread, SessionError> {
        let path = github_resource(session_id, "review-threads")?;
        let request = json!({
            "pr_url": pr_url,
            "body": body,
            "anchor": {
                "path": anchor.path,
                "side": anchor.side.wire(),
                "line": anchor.line,
                "start_line": anchor.start_line,
                "head_sha": anchor.head_sha,
                "base_sha": anchor.base_sha,
            },
        });
        self.post_review_item(&path, body, &request, "thread", decode_thread)
            .await
    }
}
