//! A pull request's inline review threads, read and written through the session's host.

use serde_json::{Map, Value, json};

use super::{github_resource, pr_query};
use crate::client::json::{
    as_object, opt_bool_or, opt_object, opt_objects, opt_str, opt_u64, req_str,
};
use crate::client::requests::{invalid_input, malformed, validate_identifier};
use crate::client::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::{pub_enums, pub_structs};

/// The provider's longest comment, in Unicode scalar values (the web's `MAX_PULL_REQUEST_COMMENT_CHARACTERS`).
pub const MAX_REVIEW_COMMENT_CHARACTERS: usize = 65_536;

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ReviewSide => "Which side of the diff a thread anchors to." {
        Left => "The base: removed lines and the old numbers of unchanged ones.",
        Right => "The head: added lines and the new numbers of unchanged ones.",
    }
}

impl ReviewSide {
    pub(crate) const fn wire(self) -> &'static str {
        match self {
            Self::Left => "LEFT",
            Self::Right => "RIGHT",
        }
    }

    pub(crate) fn parse(value: Option<&str>) -> Option<Self> {
        match value {
            Some("LEFT") => Some(Self::Left),
            Some("RIGHT") => Some(Self::Right),
            _ => None,
        }
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewComment => "One comment of a review thread." {
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub publication: Option<crate::pull_request_publication::CommentPublication> => "Provider actions and reactions for this exact comment.",
        pub id: String => "Stable id.",
        pub author: Option<String> => "The author's login.",
        pub body: String => "Markdown.",
        pub created_at: Option<String> => "ISO-8601 creation time.",
        pub url: Option<String> => "Its page.",
        pub minimized: bool => "The provider hides it.",
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewCommentPage => "A page of a thread's comments." {
        pub comments: Vec<ReviewComment> => "The comments, oldest first.",
        pub has_more: bool => "Older comments remain.",
        pub next_cursor: Option<String> => "Where the next page starts.",
        pub warning: Option<String> => "Why some could not be read.",
    }
    #[allow(clippy::struct_excessive_bools, reason = "independent facts the host reports about one thread")] #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewThread => "An inline review thread." {
        pub id: String => "Stable id.",
        pub path: String => "The file.",
        pub side: Option<ReviewSide> => "The side it anchors to; `None` for one this client does not know.",
        pub line: Option<u64> => "Its last line at the current revision; `None` once outdated.",
        pub start_line: Option<u64> => "Its first line, for a range.",
        pub start_side: Option<ReviewSide> => "The first line's side, when it differs.",
        pub original_line: Option<u64> => "Its last line when it was written.",
        pub original_start_line: Option<u64> => "Its first line when it was written.",
        pub on_file: bool => "About the whole file rather than lines.",
        pub resolved: bool => "Resolved on the provider.",
        pub outdated: bool => "The lines changed since it was written.",
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub can_change_resolution: bool => "The viewer may change this thread’s current resolved state.",
        pub can_reply: bool => "The account can reply.",
        pub diff_hunk: String => "The patch lines it was written on.",
        pub comments: ReviewCommentPage => "Its newest comments.",
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewThreadsPage => "A page of the PR's threads at one revision." {
        pub threads: Vec<ReviewThread> => "The threads.",
        pub has_more: bool => "More threads remain.",
        pub next_cursor: Option<String> => "Where the next page starts.",
        pub warning: Option<String> => "Why some could not be read.",
        pub head_sha: String => "The head the threads were read at.",
        pub base_sha: String => "The base the threads were read at.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewAnchor => "Where a new thread goes: a line, or a range of one side, at the revision on screen." {
        pub path: String => "The file.",
        pub side: ReviewSide => "The side.",
        pub line: u64 => "The last line.",
        pub start_line: Option<u64> => "The first line of a range.",
        pub head_sha: String => "The head on screen.",
        pub base_sha: String => "The base on screen.",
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

fn decode_comment(object: &Map<String, Value>) -> Result<ReviewComment, String> {
    Ok(ReviewComment {
        publication: crate::pull_request_publication::CommentPublication::read(object),
        id: req_str(object, "id")?,
        author: opt_str(object, "author")?,
        body: opt_str(object, "body")?.unwrap_or_default(),
        created_at: opt_str(object, "created_at")?,
        url: opt_str(object, "url")?,
        minimized: opt_bool_or(object, "minimized", false)?,
    })
}

fn decode_comment_page(object: &Map<String, Value>) -> Result<ReviewCommentPage, String> {
    Ok(ReviewCommentPage {
        comments: opt_objects(object, "data")?
            .into_iter()
            .map(decode_comment)
            .collect::<Result<_, _>>()?,
        has_more: opt_bool_or(object, "has_more", false)?,
        next_cursor: opt_str(object, "next_cursor")?,
        warning: opt_str(object, "warning")?,
    })
}

fn decode_thread(object: &Map<String, Value>) -> Result<ReviewThread, String> {
    let comments = match opt_object(object, "comments")? {
        Some(page) => decode_comment_page(page)?,
        None => ReviewCommentPage::default(),
    };
    let resolved = opt_bool_or(object, "resolved", false)?;
    let res_key = if resolved {
        "can_unresolve"
    } else {
        "can_resolve"
    };
    Ok(ReviewThread {
        can_change_resolution: opt_bool_or(object, res_key, false)?,
        id: req_str(object, "id")?,
        path: req_str(object, "path")?,
        side: ReviewSide::parse(opt_str(object, "side")?.as_deref()),
        line: opt_u64(object, "line")?,
        start_line: opt_u64(object, "start_line")?,
        start_side: ReviewSide::parse(opt_str(object, "start_side")?.as_deref()),
        original_line: opt_u64(object, "original_line")?,
        original_start_line: opt_u64(object, "original_start_line")?,
        on_file: opt_str(object, "subject_type")?.as_deref() == Some("FILE"),
        resolved,
        outdated: opt_bool_or(object, "outdated", false)?,
        can_reply: opt_bool_or(object, "can_reply", false)?,
        diff_hunk: opt_str(object, "diff_hunk")?.unwrap_or_default(),
        comments,
    })
}

/// Decodes a page of threads.
/// # Errors
/// A description of the first malformed field.
pub fn decode_threads_page(value: &Value) -> Result<ReviewThreadsPage, String> {
    let object = as_object(value, "review threads")?;
    Ok(ReviewThreadsPage {
        threads: opt_objects(object, "data")?
            .into_iter()
            .map(decode_thread)
            .collect::<Result<_, _>>()?,
        has_more: opt_bool_or(object, "has_more", false)?,
        next_cursor: opt_str(object, "next_cursor")?,
        warning: opt_str(object, "warning")?,
        head_sha: opt_str(object, "head_sha")?.unwrap_or_default(),
        base_sha: opt_str(object, "base_sha")?.unwrap_or_default(),
    })
}

impl<T: HttpTransport> ClientCore<T> {
    /// A page of `pr_url`'s review threads: the first, or the one after `after`'s cursor at its revision (`after` = cursor, head, base).
    /// # Errors
    /// The host read errors (see [`ClientCore::pull_request_info`]) and [`SessionError::MalformedResponse`].
    pub async fn pull_request_review_threads(
        &self,
        session_id: &str,
        pr_url: &str,
        after: Option<(&str, &str, &str)>,
    ) -> Result<ReviewThreadsPage, SessionError> {
        let path = github_resource(session_id, "review-threads")?;
        let mut query = pr_query(Some(pr_url));
        if let Some((cursor, head, base)) = after {
            query.push(("after", cursor.to_owned()));
            query.push(("head_sha", head.to_owned()));
            query.push(("base_sha", base.to_owned()));
        }
        let result = self.host_resource_read(&path, &query).await;
        self.dispatch();
        decode_threads_page(&result?).map_err(malformed(&path))
    }

    /// The page of `thread_id`'s comments after `cursor`.
    /// # Errors
    /// As [`ClientCore::pull_request_review_threads`].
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
        let result = self.host_resource_read(&path, &query).await;
        self.dispatch();
        let value = result?;
        decode_comment_page(as_object(&value, "comments").map_err(malformed(&path))?)
            .map_err(malformed(&path))
    }

    async fn post_review_item<R>(
        &self,
        path: &str,
        body: &str,
        request: &Value,
        field: &str,
        decode: impl FnOnce(&Map<String, Value>) -> Result<R, String>,
    ) -> Result<R, SessionError> {
        if let Some(reason) = review_comment_problem(body) {
            return Err(invalid_input(reason));
        }
        let result = self.write_pull_request_resource(path, request).await;
        self.dispatch();
        let value = result?;
        let bad = malformed(path);
        let object = as_object(&value, field).map_err(&bad)?;
        let nested = opt_object(object, field)
            .map_err(&bad)?
            .ok_or_else(|| bad(format!("`{field}` is missing")))?;
        decode(nested).map_err(&bad)
    }

    /// Replies to `thread_id`; answers the reply as the provider stored it.
    /// # Errors
    /// [`SessionError::InvalidInput`] for a blank or too-long reply; the write errors, with the host's reason in [`SessionError::Rejected`].
    pub async fn reply_to_review_thread(
        &self,
        session_id: &str,
        pr_url: &str,
        thread_id: &str,
        body: &str,
    ) -> Result<ReviewComment, SessionError> {
        validate_identifier(thread_id)?;
        let path = github_resource(session_id, &format!("review-threads/{thread_id}/replies"))?;
        let request = json!({ "pr_url": pr_url, "body": body });
        self.post_review_item(&path, body, &request, "comment", decode_comment)
            .await
    }

    /// Starts a review thread at `anchor`; answers the thread as the provider stored it.
    /// # Errors
    /// As [`ClientCore::reply_to_review_thread`].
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
