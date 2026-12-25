//! A pull request's inline review threads, read and written through the session's host.

use serde_json::{Value, json};

use super::{github_resource, pr_query};
use crate::client::json::Obj;
use crate::client::requests::{invalid_input, malformed, validate_identifier};
use crate::macros::enum_table;

pub const MAX_REVIEW_COMMENT_CHARACTERS: usize = 65_536;

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ReviewSide { Left, Right }
}
enum_table! {
    impl ReviewSide;
    pub(crate) const fn wire;
    fn from_wire;
    { Left => "LEFT", Right => "RIGHT" }
}
impl_fns! { ReviewSide { pub(crate) fn parse(value: Option<&str>) -> Option<Self> => value.and_then(Self::from_wire); } }
client_records! {
    uniffi pub struct ReviewComment {
        ?publication: Option<crate::pull_request_publication::CommentPublication>,
        id: String, author: Option<String>, body: String, created_at: Option<String>,
        url: Option<String>, minimized: bool,
    }
    [Clone, Default, PartialEq, Eq, Hash] uniffi pub struct ReviewCommentPage {
        comments: Vec<ReviewComment>, has_more: bool, next_cursor: Option<String>, warning: Option<String>,
    }
    uniffi pub struct ReviewThread {
        id: String, path: String, side: Option<ReviewSide>, line: Option<u64>, start_line: Option<u64>,
        start_side: Option<ReviewSide>, original_line: Option<u64>, original_start_line: Option<u64>,
        on_file: bool, resolved: bool, outdated: bool, ?(false) can_change_resolution: bool,
        can_reply: bool, diff_hunk: String, comments: ReviewCommentPage,
    }
    [Clone, Default, PartialEq, Eq, Hash] uniffi pub struct ReviewThreadsPage {
        threads: Vec<ReviewThread>, has_more: bool, next_cursor: Option<String>,
        warning: Option<String>, head_sha: String, base_sha: String,
    }
    uniffi pub struct ReviewAnchor {
        path: String, side: ReviewSide, line: u64, start_line: Option<u64>, head_sha: String, base_sha: String,
    }
}
decoders! {
    pub fn decode_threads_page(obj, "review threads") -> ReviewThreadsPage {
        threads: map_objs("data", decode_thread), has_more: bool, next_cursor: str,
        warning: str, head_sha: str_or, base_sha: str_or,
    }
}
fns! {
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)]
    pub fn review_comment_problem(body: &str) -> Option<String> => {
        if body.trim().is_empty() { return Some("Write a comment before posting it.".to_owned()); }
        (body.chars().count() > MAX_REVIEW_COMMENT_CHARACTERS)
            .then(|| format!("A comment can be at most {MAX_REVIEW_COMMENT_CHARACTERS} characters."))
    };
    fn decode_comment(obj: Obj<'_>) -> Result<ReviewComment, String> => decode_obj! { obj => ReviewComment {
        publication = crate::pull_request_publication::CommentPublication::read(obj.0),
        id: req_str, author: str, body: str_or, created_at: str, url: str, minimized: bool,
    }};
    fn decode_comment_page(obj: Obj<'_>) -> Result<ReviewCommentPage, String> => decode_obj! { obj => ReviewCommentPage {
        comments: map_objs("data", decode_comment), has_more: bool, next_cursor: str, warning: str,
    }};
    fn decode_thread(obj: Obj<'_>) -> Result<ReviewThread, String> => {
        let comments = obj.obj("comments")?.map_or_else(|| Ok(ReviewCommentPage::default()), decode_comment_page)?;
        let resolved = obj.bool("resolved")?;
        let res_key = if resolved { "can_unresolve" } else { "can_resolve" };
        decode_obj! { obj => ReviewThread {
            can_change_resolution: bool(res_key), id: req_str, path: req_str,
            side = ReviewSide::parse(obj.str("side")?.as_deref()), line: opt_u64, start_line: opt_u64,
            start_side = ReviewSide::parse(obj.str("start_side")?.as_deref()),
            original_line: opt_u64, original_start_line: opt_u64,
            on_file = obj.str("subject_type")?.as_deref() == Some("FILE"),
            = resolved, outdated: bool, can_reply: bool, diff_hunk: str_or, = comments,
        }}
    };
}
client_methods! {
    pub async fn pull_request_review_threads(&self, session_id: &str, pr_url: &str, after: Option<(&str, &str, &str)>) -> ReviewThreadsPage => {
        let path = github_resource(session_id, "review-threads")?;
        let mut query = pr_query(Some(pr_url));
        if let Some((cursor, head, base)) = after {
            query.extend([("after", cursor.to_owned()), ("head_sha", head.to_owned()), ("base_sha", base.to_owned())]);
        }
        decode_threads_page(&dispatch!(self, self.host_resource_read(&path, &query).await)?).map_err(malformed(&path))
    };
    pub async fn review_thread_comments(&self, session_id: &str, pr_url: &str, thread_id: &str, cursor: &str) -> ReviewCommentPage => {
        validate_identifier(thread_id)?;
        let path = github_resource(session_id, &format!("review-threads/{thread_id}/comments"))?;
        let mut query = pr_query(Some(pr_url));
        query.push(("after", cursor.to_owned()));
        let value = dispatch!(self, self.host_resource_read(&path, &query).await)?;
        Obj::of(&value, "comments").and_then(decode_comment_page).map_err(malformed(&path))
    };
    async fn post_review_item [R] (&self, path: &str, body: &str, request: &Value, field: &str, decode: impl FnOnce(Obj<'_>) -> Result<R, String>) -> R => {
        if let Some(reason) = review_comment_problem(body) { return Err(invalid_input(reason)); }
        let value = dispatch!(self, self.write_pull_request_resource(path, request).await)?;
        Obj::of(&value, field).and_then(|o| o.obj(field)?.ok_or_else(|| format!("`{field}` is missing"))).and_then(decode).map_err(malformed(path))
    };
    pub async fn reply_to_review_thread(&self, session_id: &str, pr_url: &str, thread_id: &str, body: &str) -> ReviewComment => {
        validate_identifier(thread_id)?;
        let path = github_resource(session_id, &format!("review-threads/{thread_id}/replies"))?;
        self.post_review_item(&path, body, &json!({"pr_url": pr_url, "body": body}), "comment", decode_comment).await
    };
    pub async fn create_review_thread(&self, session_id: &str, pr_url: &str, body: &str, anchor: &ReviewAnchor) -> ReviewThread => {
        let path = github_resource(session_id, "review-threads")?;
        let request = json!({
            "pr_url": pr_url, "body": body,
            "anchor": { "path": anchor.path, "side": anchor.side.wire(), "line": anchor.line,
                        "start_line": anchor.start_line, "head_sha": anchor.head_sha, "base_sha": anchor.base_sha },
        });
        self.post_review_item(&path, body, &request, "thread", decode_thread).await
    };
}
