//! File review comments, local review comments on pull request diffs, and the Inbox's comment side.

use std::collections::BTreeSet;

use serde_json::{Map, Value, json};

use super::events::MessageSent;
use super::json::Obj;
use super::pull_request_detail::reviews::ReviewSide;
use super::requests::{
    invalid_input, malformed, malformed_detail, rejected, session_path, validate_identifier,
};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct FileComment => "Comment anchored to a range of a workspace file." {
        pub id: String, pub session_id: String, pub path: String, pub body: String,
        pub is_open: bool, pub anchor: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub start_index: Option<u64>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub end_index: Option<u64>,
        pub author: Option<String>, pub created_at: i64, pub updated_at_micros: u64,
    }
}

/// The comments the Inbox lists: open, by someone other than `viewer_id`, unseen; newest first.
#[must_use]
pub fn comment_inbox(
    comments: &[FileComment],
    seen_ids: &BTreeSet<String>,
    viewer_id: Option<&str>,
) -> Vec<FileComment> {
    let mut items: Vec<FileComment> = comments
        .iter()
        .filter(|comment| comment.is_open && !seen_ids.contains(&comment.id))
        .filter(|comment| {
            comment
                .author
                .as_deref()
                .is_some_and(|author| Some(author) != viewer_id)
        })
        .cloned()
        .collect();
    items.sort_by(|left, right| {
        right
            .created_at
            .cmp(&left.created_at)
            .then(right.updated_at_micros.cmp(&left.updated_at_micros))
    });
    items
}

/// The 1-based line of `text` holding the character (code point) at `offset`, as a comment's `start_index` counts; `None` past the end of `text`.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn line_at_character(text: &str, offset: u64) -> Option<u64> {
    let mut line = 1_u64;
    let mut characters = text.chars();
    for _ in 0..offset {
        if characters.next()? == '\n' {
            line += 1;
        }
    }
    Some(line)
}

/// The 0-based character (code point) range of `text`'s 1-based `line`, without its line break, as a comment's `start_index` and `end_index` count; `None` past the last line.
#[must_use]
pub fn line_character_range(text: &str, line: u64) -> Option<(u64, u64)> {
    let mut start = 0_u64;
    for (number, segment) in (1_u64..).zip(text.split('\n')) {
        let end = start + segment.chars().fold(0_u64, |count, _| count + 1);
        if number == line {
            return Some((start, end));
        }
        start = end + 1;
    }
    None
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct NewFileComment => "A new comment on a range of a workspace file." {
        pub path: String, pub body: String, pub start_index: u64, pub end_index: u64, pub anchor: Option<String>,
    }
}

/// The comments on `path`, open and sent, in file order, each with the 1-based line it starts on.
#[must_use]
pub fn file_comment_lines(
    comments: &[FileComment],
    path: &str,
    text: &str,
) -> Vec<(Option<u64>, FileComment)> {
    let mut lines: Vec<(Option<u64>, FileComment)> = comments
        .iter()
        .filter(|comment| comment.path == path)
        .map(|comment| {
            let start = if comment.is_open {
                anchored_start(comment, text)
            } else {
                comment.start_index
            };
            let line = start.and_then(|start| line_at_character(text, start));
            let mut positioned = comment.clone();
            if let (Some(start), Some(anchor)) = (start, &comment.anchor)
                && (Some(start) != comment.start_index || comment.end_index.is_none())
            {
                let length = u64::try_from(anchor.chars().count()).unwrap_or(u64::MAX);
                positioned.end_index = start.checked_add(length);
            }
            positioned.start_index = start;
            (line, positioned)
        })
        .collect();
    lines.sort_by_key(|(line, comment)| (line.is_none(), *line, comment.created_at));
    lines
}

const ANCHOR_SEARCH_WINDOW: u64 = 200;

/// Where `comment`'s anchor is in `text` now, as the web's `classifyAndRemapComments`: the occurrence nearest the stored start within [`ANCHOR_SEARCH_WINDOW`], else the first one, else the stored start.
#[must_use]
pub fn anchored_start(comment: &FileComment, text: &str) -> Option<u64> {
    let (Some(anchor), Some(stored)) = (comment.anchor.as_deref(), comment.start_index) else {
        return comment.start_index;
    };
    let anchor_length = anchor.chars().fold(0_u64, |count, _| count + 1);
    let window = stored.saturating_sub(ANCHOR_SEARCH_WINDOW)
        ..=stored
            .saturating_add(anchor_length)
            .saturating_add(ANCHOR_SEARCH_WINDOW);
    let mut first = None;
    let mut nearest: Option<u64> = None;
    let mut characters = 0_u64;
    let mut counted_to = 0_usize;
    let mut from = 0_usize;
    while let Some(found) = text.get(from..).and_then(|rest| rest.find(anchor)) {
        let byte = from + found;
        characters += text.get(counted_to..byte).map_or(0, |between| {
            between.chars().fold(0_u64, |count, _| count + 1)
        });
        counted_to = byte;
        first.get_or_insert(characters);
        if window.contains(&characters)
            && nearest.is_none_or(|best| characters.abs_diff(stored) < best.abs_diff(stored))
        {
            nearest = Some(characters);
        }
        // The next occurrence may overlap this one, as the web's `indexOf(anchor, from + 1)`.
        from = byte
            + text
                .get(byte..)
                .and_then(|rest| rest.chars().next())
                .map_or(1, char::len_utf8);
    }
    nearest.or(first).or(Some(stored))
}

fn comment_from(value: &Value) -> Result<FileComment, String> {
    let obj = Obj::of(value, "a comment")?;
    decode_obj! { obj => FileComment {
        id: req_str, session_id: req_str("conversation_id"), path: req_str, body: req_str,
        is_open = obj.req_str("status")? == "draft", anchor: trimmed("anchor_content"),
        start_index: opt_u64, end_index: opt_u64, author: non_empty("created_by"),
        created_at: req_i64, updated_at_micros: u64("updated_at"),
    }}
}

impl<T: HttpTransport> ClientCore<T> {
    /// Every comment on `session_id`'s files.
    pub async fn session_comments(
        &self,
        session_id: &str,
    ) -> Result<Vec<FileComment>, SessionError> {
        let path = session_path(session_id, "/comments")?;
        self.get_decoded(&path, &[], |value| {
            value
                .as_array()
                .ok_or_else(|| "not a list".to_owned())?
                .iter()
                .map(comment_from)
                .collect()
        })
        .await
    }

    /// Leaves `comment` on `session_id`'s file.
    pub async fn add_session_comment(
        &self,
        session_id: &str,
        comment: &NewFileComment,
    ) -> Result<FileComment, SessionError> {
        let path = session_path(session_id, "/comments")?;
        if comment.body.trim().is_empty() || comment.path.is_empty() {
            return Err(invalid_input("Write a comment first."));
        }
        if comment.end_index < comment.start_index {
            return Err(invalid_input("The commented range is invalid."));
        }
        let body = json!({
            "path": comment.path, "body": comment.body.trim(),
            "start_index": comment.start_index, "end_index": comment.end_index,
            "anchor_content": comment.anchor,
        });
        self.write_decoded("POST", &path, &body, comment_from).await
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct CommentUpdate => "A change to a comment: its text, its state, or both." {
        pub body: Option<String>, pub open: Option<bool>,
    }
}

const HOST_OFFLINE_COMMENTS: &str = "The host for this session is offline, so the comments weren\u{2019}t sent. Try again once it reconnects.";

impl<T: HttpTransport> ClientCore<T> {
    /// Edits, resolves or reopens a comment on `session_id`'s files.
    pub async fn update_session_comment(
        &self,
        session_id: &str,
        comment_id: &str,
        update: &CommentUpdate,
    ) -> Result<FileComment, SessionError> {
        let path = session_path(session_id, &format!("/comments/{comment_id}"))?;
        validate_identifier(comment_id)?;
        let mut body = Map::new();
        if let Some(text) = &update.body {
            if text.trim().is_empty() {
                return Err(invalid_input("Write a comment first."));
            }
            body.insert("body".into(), json!(text.trim()));
        }
        if let Some(open) = update.open {
            body.insert(
                "status".into(),
                json!(if open { "draft" } else { "addressed" }),
            );
        }
        if body.is_empty() {
            return Err(invalid_input("Nothing to change."));
        }
        self.write_decoded("PATCH", &path, &Value::Object(body), comment_from)
            .await
    }

    /// Deletes a comment on `session_id`'s files.
    pub async fn delete_session_comment(
        &self,
        session_id: &str,
        comment_id: &str,
    ) -> Result<(), SessionError> {
        let path = session_path(session_id, &format!("/comments/{comment_id}"))?;
        validate_identifier(comment_id)?;
        self.delete(&path).await
    }

    /// Sends comments to the agent, as the web's "Address All": the server marks them sent and formats them into one message, which goes to the session as the user's message.
    pub async fn send_comments_to_agent(
        &self,
        session_id: &str,
        comment_ids: &[String],
    ) -> Result<MessageSent, SessionError> {
        let path = session_path(session_id, "/comments/send")?;
        if comment_ids.is_empty() {
            return Err(invalid_input("There are no open comments to send."));
        }
        for id in comment_ids {
            validate_identifier(id)?;
        }
        let value = self
            .write_json("POST", &path, &json!({ "comment_ids": comment_ids }))
            .await?;
        let message = value
            .get("formatted_message")
            .and_then(Value::as_str)
            .ok_or_else(|| {
                malformed_detail(format!("{path}: `formatted_message` is not a string"))
            })?
            .to_owned();
        let error = match self.send_reply(session_id, &message).await {
            Ok(sent) => return Ok(sent),
            Err(error) => error,
        };
        let reopen = CommentUpdate {
            body: None,
            open: Some(true),
        };
        for id in comment_ids {
            if self
                .update_session_comment(session_id, id, &reopen)
                .await
                .is_err()
            {
                break;
            }
        }
        Err(match error {
            SessionError::HostOffline { .. } => SessionError::HostOffline {
                message: HOST_OFFLINE_COMMENTS.to_owned(),
            },
            other => other,
        })
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReviewCommentAnchor => "Diff coordinates of a local review comment." {
        pub pr_url: String, pub side: ReviewSide, pub line: u64,
        pub start_line: Option<u64>, pub head_sha: String, pub base_sha: String,
    }
}

impl ReviewCommentAnchor {
    fn to_json(&self) -> Value {
        json!({
            "pr_url": self.pr_url, "side": self.side.wire(), "line": self.line,
            "start_line": self.start_line, "head_sha": self.head_sha, "base_sha": self.base_sha,
        })
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct LocalReviewComment => "Session-only review comment on a pull request diff." {
        pub id: String, pub session_id: String, pub path: String,
        pub start_index: u64, pub end_index: u64, pub body: String, pub status: String,
        pub created_at: i64, pub updated_at: u64, pub anchor_content: Option<String>,
        pub author: Option<String>, pub anchor: ReviewCommentAnchor,
    }
}

impl LocalReviewComment {
    /// Whether it is open (not yet addressed).
    #[must_use]
    pub fn is_open(&self) -> bool {
        self.status == "draft"
    }
}

fn anchor_from(obj: Obj<'_>) -> Result<ReviewCommentAnchor, String> {
    let side =
        ReviewSide::parse(obj.str("side")?.as_deref()).ok_or("`side` is not LEFT or RIGHT")?;
    let line = obj
        .opt_u64("line")?
        .filter(|line| *line > 0)
        .ok_or("`line` is not a positive line")?;
    let start_line = obj.opt_u64("start_line")?;
    if start_line.is_some_and(|start| start == 0 || start > line) {
        return Err("`start_line` is not a line before `line`".to_owned());
    }
    decode_obj! { obj => ReviewCommentAnchor {
        pr_url: req_str, = side, = line, = start_line, head_sha: req_str, base_sha: req_str,
    }}
}

fn review_comment_from(value: &Value) -> Result<Option<LocalReviewComment>, String> {
    let obj = Obj::of(value, "a comment")?;
    let Some(anchor) = obj.obj("anchor_metadata")? else {
        return Ok(None);
    };
    decode_obj! { obj => LocalReviewComment {
        id: req_str, session_id: req_str("conversation_id"), path: req_str,
        start_index: u64, end_index: u64, body: req_str, status: req_str,
        created_at: req_i64, updated_at: u64, anchor_content: str,
        author: non_empty("created_by"), anchor = anchor_from(anchor)?,
    }}
    .map(Some)
}

fn snapshot(comment: &LocalReviewComment) -> String {
    let a = &comment.anchor;
    let fields = |indent: &str, rows: &[(&str, Value)]| -> String {
        rows.iter()
            .map(|(k, v)| format!("{indent}\"{k}\": {v}"))
            .collect::<Vec<_>>()
            .join(",\n")
    };
    let body = fields(
        "  ",
        &[
            ("id", json!(comment.id)),
            ("conversation_id", json!(comment.session_id)),
            ("path", json!(comment.path)),
            ("start_index", json!(comment.start_index)),
            ("end_index", json!(comment.end_index)),
            ("body", json!(comment.body)),
            ("status", json!(comment.status)),
            ("created_at", json!(comment.created_at)),
            ("updated_at", json!(comment.updated_at)),
            ("anchor_content", json!(comment.anchor_content)),
            ("created_by", json!(comment.author)),
        ],
    );
    let anchor = fields(
        "    ",
        &[
            ("pr_url", json!(a.pr_url)),
            ("side", json!(a.side.wire())),
            ("line", json!(a.line)),
            ("start_line", json!(a.start_line)),
            ("head_sha", json!(a.head_sha)),
            ("base_sha", json!(a.base_sha)),
        ],
    );
    format!("{{\n{body},\n  \"anchor_metadata\": {{\n{anchor}\n  }}\n}}")
}

/// The fence language the web marks attached review comments with.
pub const LOCAL_REVIEW_COMMENT_LANGUAGE: &str = "local-review-comment";

/// The text a message sends for attached review comments (the web's `formatLocalReviewComments`).
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn format_local_review_comments(
    comments: &[LocalReviewComment],
    include_instruction: bool,
) -> String {
    let mut parts = Vec::new();
    if include_instruction {
        parts.push("Please address these local review comments:".to_owned());
    }
    for comment in comments {
        // Keeps quoted attachment markers out of the chat's mention-rewriting pass.
        let body = snapshot(comment).replace("[Attached", "\\u005bAttached");
        parts.push(format!("```{LOCAL_REVIEW_COMMENT_LANGUAGE}\n{body}\n```"));
    }
    parts.join("\n\n")
}

const MAX_COMMENT_PAGES: usize = 200;

const ANCHOR_LOST: &str = "This server did not preserve the review location. Your draft is saved.";

impl<T: HttpTransport> ClientCore<T> {
    /// The session's review comments on pull request diffs, oldest first.
    pub async fn session_review_comments(
        &self,
        session_id: &str,
    ) -> Result<Vec<LocalReviewComment>, SessionError> {
        let mut comments = dispatch!(self, self.review_comment_pages(session_id).await)?;
        comments.sort_by(|left, right| {
            left.created_at
                .cmp(&right.created_at)
                .then_with(|| left.id.cmp(&right.id))
        });
        Ok(comments)
    }

    async fn review_comment_pages(
        &self,
        session_id: &str,
    ) -> Result<Vec<LocalReviewComment>, SessionError> {
        let path = session_path(session_id, "/comments")?;
        let err = malformed(&path);
        let mut comments = Vec::new();
        let mut cursor: Option<String> = None;
        for _ in 0..MAX_COMMENT_PAGES {
            let mut query = vec![
                ("include_pr_comments", "true".to_owned()),
                ("limit", "100".to_owned()),
            ];
            if let Some(after) = &cursor {
                query.push(("after", after.clone()));
            }
            let value = self.get_json(&path, &query).await?;
            if value.is_array() {
                return Ok(comments);
            }
            let obj = Obj::of(&value, "the page").map_err(&err)?;
            comments.extend(
                obj.list("comments", review_comment_from)
                    .map_err(&err)?
                    .into_iter()
                    .flatten(),
            );
            let next = obj.str("next_cursor").map_err(&err)?;
            if next.is_none() {
                return Ok(comments);
            }
            if next == cursor {
                return Err(SessionError::InvalidPagination);
            }
            cursor = next;
        }
        Err(SessionError::InvalidPagination)
    }

    /// Leaves a comment for the session's agent on lines of a pull request's diff.
    pub async fn add_review_comment(
        &self,
        session_id: &str,
        path: &str,
        body: &str,
        anchor: &ReviewCommentAnchor,
    ) -> Result<LocalReviewComment, SessionError> {
        let route = session_path(session_id, "/comments")?;
        if body.trim().is_empty() || path.is_empty() {
            return Err(invalid_input("Write a comment first."));
        }
        let request = json!({
            "path": path, "body": body, "start_index": 0, "end_index": 0,
            "anchor_metadata": anchor.to_json(),
        });
        let value = dispatch!(self, self.write_json("POST", &route, &request).await)?;
        if let Some(comment) = review_comment_from(&value)
            .ok()
            .flatten()
            .filter(|c| c.session_id == session_id && c.path == path && c.anchor == *anchor)
        {
            return Ok(comment);
        }
        let removed = match value.get("id").and_then(Value::as_str) {
            Some(id) => self.delete_session_comment(session_id, id).await,
            None => Err(malformed_detail(format!("{route}: the comment has no id"))),
        };
        let suffix = match removed {
            Ok(()) | Err(SessionError::Rejected { status: 404, .. }) => {
                "Update the server before retrying."
            }
            Err(_) => "A comment may remain in Files; remove it before retrying.",
        };
        Err(rejected(422, format!("{ANCHOR_LOST} {suffix}")))
    }
}

#[cfg(test)]
#[path = "comments_review_tests.rs"]
mod review_tests;

#[cfg(test)]
mod tests {
    use super::super::test_support::prelude::*;
    use super::*;

    const COMMENTS: &str = r#"[{"id":"c1","conversation_id":"s1","path":"a.rs","start_index":0,"end_index":3,"body":"old","status":"draft","created_at":10,"updated_at":10000000,"anchor_content":"fn ","created_by":"bob@x"},{"id":"c2","conversation_id":"s1","path":"a.rs","start_index":0,"end_index":3,"body":"new","status":"draft","created_at":20,"updated_at":20000001,"anchor_content":null,"created_by":"bob@x"},{"id":"c3","conversation_id":"s1","path":"b.rs","start_index":0,"end_index":1,"body":"done","status":"addressed","created_at":30,"updated_at":30000000,"created_by":"bob@x"},{"id":"c4","conversation_id":"s1","path":"b.rs","start_index":0,"end_index":1,"body":"mine","status":"draft","created_at":40,"updated_at":40000000,"created_by":"me@x"},{"id":"c5","conversation_id":"s1","path":"b.rs","start_index":0,"end_index":1,"body":"anon","status":"draft","created_at":50,"updated_at":50000000,"created_by":null},{"id":"c6","conversation_id":"s1","path":"b.rs","start_index":0,"end_index":1,"body":"same","status":"draft","created_at":20,"updated_at":20000009,"created_by":"carol@x"}]"#;

    fn comment_at(start: u64, anchor: Option<&str>) -> FileComment {
        FileComment {
            id: "c".into(),
            session_id: "s1".into(),
            path: "a.rs".into(),
            body: "b".into(),
            is_open: true,
            anchor: anchor.map(str::to_owned),
            start_index: Some(start),
            end_index: None,
            author: None,
            created_at: 1,
            updated_at_micros: 1,
        }
    }

    #[test]
    fn line_ranges_anchors_and_inbox() {
        for_cases! { (text, line, want) in {
            ("ab\ncd\n", 1, Some((0, 2))); ("é\nñx", 2, Some((2, 4)));
            ("", 1, Some((0, 0))); ("ab\ncd", 3, None); ("ab", 0, None);
        } { assert_eq!(line_character_range(text, line), want); }}
        for_cases! { (text, ch, want) in { ("a\nb\nc", 2, Some(2)); ("é\nñ\nc", 4, Some(3)); ("ab", 3, None); } {
            assert_eq!(line_at_character(text, ch), want);
        }}
        let text = format!("x = 1\n{}x = 1\n", "y\n".repeat(150));
        let far = format!("{}aaa", "z".repeat(900));
        for_cases! { (start, anchor, src, want) in {
            (2, Some("cd"), "é\nabcd", Some(4)); (306, Some("x = 1"), text.as_str(), Some(306));
            (3, Some("gone"), "abcd", Some(3)); (u64::MAX, Some("cd"), "abcd", Some(2));
            (0, Some("aa"), far.as_str(), Some(900));
        } { assert_eq!(anchored_start(&comment_at(start, anchor), src), want); }}
        let t = RouteTransport::local();
        t.ok("/v1/sessions/s1/comments", COMMENTS).ok("/v1/sessions", r#"{"data":[{"id":"a","status":"idle","created_at":1,"comments_count":3},{"id":"b","status":"idle","created_at":1}],"has_more":false}"#);
        let c = connected(t);
        let all = run(c.session_comments("s1")).unwrap();
        let inb: Vec<_> = comment_inbox(&all, &BTreeSet::from(["c1".into()]), Some("me@x"))
            .into_iter()
            .map(|x| x.id)
            .collect();
        let sess = run(c.sessions()).unwrap();
        let mut moved = comment_at(0, Some("é🙂"));
        moved.end_index = Some(2);
        let mut unanchored = comment_at(4, None);
        unanchored.end_index = Some(7);
        let mut sent = moved.clone();
        sent.is_open = false;
        let pos: Vec<_> = file_comment_lines(
            &[moved, unanchored, sent, comment_at(0, Some("é🙂"))],
            "a.rs",
            "x\r\né🙂xyz",
        )
        .into_iter()
        .map(|(l, x)| (l, x.start_index, x.end_index))
        .collect();
        eqs! {
            (inb, comment_inbox(&all, &BTreeSet::new(), None).len()) => (vec!["c6".into(), "c2".into()], 4);
            (sess[0].comments_count, sess[1].comments_count) => (3, 0);
            pos => [(Some(1), Some(0), Some(2)), (Some(2), Some(3), Some(5)), (Some(2), Some(4), Some(7)), (Some(2), Some(3), Some(5))];
        }
        chk! { run(c.session_comments("a/b")) => Err(SessionError::InvalidIdentifier { .. }); }
    }

    #[test]
    fn comment_crud_and_malformed() {
        use SessionError as E;
        let wt = RouteTransport::local();
        wt.ok("/v1/sessions/s1/comments", r#"{"id":"c9","conversation_id":"s1","path":"a.rs","start_index":3,"end_index":5,"body":"why?","status":"draft","created_at":10,"updated_at":10,"anchor_content":"cd","created_by":null}"#)
          .ok("/v1/sessions/s1/comments/c1", r#"{"id":"c1","conversation_id":"s1","path":"a.rs","start_index":0,"end_index":1,"body":"new","status":"addressed","created_at":1,"updated_at":2}"#);
        let c = connected(wt);
        let draft = NewFileComment {
            path: "a.rs".into(),
            body: " why? ".into(),
            start_index: 3,
            end_index: 5,
            anchor: Some("cd".into()),
        };
        let (mut blank, mut rev) = (draft.clone(), draft.clone());
        (blank.body, rev.start_index) = ("  ".into(), 6);
        let upd = CommentUpdate {
            body: Some(" new ".into()),
            open: Some(false),
        };
        let reopen = CommentUpdate {
            body: None,
            open: Some(true),
        };
        let added = run(c.add_session_comment("s1", &draft)).unwrap().id;
        let closed = !run(c.update_session_comment("s1", "c1", &upd))
            .unwrap()
            .is_open;
        run(c.update_session_comment("s1", "c1", &reopen)).unwrap();
        run(c.delete_session_comment("s1", "c1")).unwrap();
        let w = c.transport().writes();
        let mt = RouteTransport::local();
        for p in [
            "/v1/sessions/conv_a/comments",
            "/v1/sessions/conv_a/comments/c1",
            "/v1/sessions/conv_a/comments/send",
        ] {
            mt.ok(p, r#"{"id":5,"formatted_message":5}"#);
        }
        let mc = connected(mt);
        assert!(closed);
        eqs! {
            (added.as_str(), w[1].method.as_str(), w[3].method.as_str()) => ("c9", "PATCH", "DELETE");
            body_json(&w[1]) => json!({"body": "new", "status": "addressed"});
        }
        chk! {
            run(c.add_session_comment("s1", &blank)) => Err(E::InvalidInput { .. });
            run(c.add_session_comment("s1", &rev)) => Err(E::InvalidInput { .. });
            run(c.update_session_comment("s1", "c1", &CommentUpdate::default())) => Err(E::InvalidInput { .. });
            run(c.delete_session_comment("s1", "a/b")) => Err(E::InvalidIdentifier { .. });
            run(mc.add_session_comment("conv_a", &draft)) => Err(E::MalformedResponse { .. });
            run(mc.update_session_comment("conv_a", "c1", &reopen)) => Err(E::MalformedResponse { .. });
            run(mc.send_comments_to_agent("conv_a", &["c1".into()])) => Err(E::MalformedResponse { .. });
        }
    }

    #[test]
    fn comment_send_and_rollback() {
        use SessionError as E;
        let (send_p, ev_p) = (
            "/v1/sessions/conv_a/comments/send",
            "/v1/sessions/conv_a/events",
        );
        let t = RouteTransport::local();
        t.ok(
            send_p,
            r#"{"formatted_message":"Please:\n- a.rs:1","sent_comment_ids":["c1","c2"]}"#,
        )
        .ok(ev_p, r#"{"queued":true}"#);
        let sc = connected(t);
        let ids = ["c1".to_owned(), "c2".to_owned()];
        run(sc.send_comments_to_agent("conv_a", &ids)).unwrap();
        let mk = |ev: Reply, patch: Reply| {
            let ft = RouteTransport::local();
            ft.ok(
                send_p,
                r#"{"formatted_message":"m","sent_comment_ids":["c1"]}"#,
            )
            .respond(None, ev_p, None, ev)
            .respond(None, "/v1/sessions/conv_a/comments/c1", None, patch);
            connected(ft)
        };
        let draft_rep = Reply::json(
            200,
            r#"{"id":"c1","conversation_id":"conv_a","path":"a.rs","body":"b","status":"draft","created_at":1}"#,
        );
        let r1 = mk(Reply::json(400, r#"{"detail":"no"}"#), draft_rep.clone());
        let r2 = mk(
            Reply::json(400, r#"{"detail":"no"}"#),
            Reply::json(500, "{}"),
        );
        let r3 = mk(
            Reply::json(503, r#"{"error":{"code":"host_offline","message":"Off"}}"#),
            draft_rep,
        );
        assert!(run(r1.send_comments_to_agent("conv_a", &ids[..1])).is_err());
        chk! {
            run(sc.send_comments_to_agent("conv_a", &[])) => Err(E::InvalidInput { .. });
            run(r2.send_comments_to_agent("conv_a", &ids)) => Err(E::Rejected { .. });
            run(r3.send_comments_to_agent("conv_a", &ids[..1])) => Err(E::HostOffline { message }) if message == HOST_OFFLINE_COMMENTS;
        }
        eqs! {
            lines_after_connect(&sc) => [format!("POST {send_p}"), format!("POST {ev_p}")];
            body_json(r1.transport().writes().last().unwrap()) => json!({"status": "draft"});
            r2.transport().writes().iter().filter(|x| x.method == "PATCH").count() => 1;
        }
    }
}
