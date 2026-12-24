//! The Inbox's file comments and inline replies, and the Usage page's report. The rules are
//! `omnigent_core::comments` and `omnigent_core::usage`.

use std::collections::BTreeSet;

use omnigent_core::comments as comments_core;
use omnigent_core::html_comments;
pub use omnigent_core::inbox::LatestOutput;
use omnigent_core::usage as usage_core;
pub use omnigent_core::usage::{
    CostShare, DailyCost, ModelCost, SessionUsage, UsageReport, UsageWindow,
};

use crate::client::{ClientCore, MessageSent};
use crate::errors::CoreError;

/// A comment someone left on a range of a session's workspace file.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct FileComment {
    /// Id.
    pub id: String,
    /// The session.
    pub session_id: String,
    /// File path relative to the workspace root.
    pub path: String,
    /// The comment.
    pub body: String,
    /// Open, not yet addressed.
    pub is_open: bool,
    /// The commented text when it was left.
    pub anchor: Option<String>,
    /// Where the commented range starts, a character offset in the file.
    #[uniffi(default)]
    pub start_index: Option<u64>,
    /// The exclusive end of the character range, when available.
    #[uniffi(default)]
    pub end_index: Option<u64>,
    /// Who left it; `None` in single-user mode.
    pub author: Option<String>,
    /// Created, Unix seconds.
    pub created_at: i64,
    /// Last change, Unix microseconds.
    pub updated_at_micros: u64,
}

/// The 1-based line of `text` holding the character (code point) at `offset`, as a comment's
/// `start_index` counts; `None` past the end of `text`.
#[must_use]
#[uniffi::export]
pub fn line_at_character(text: String, offset: u64) -> Option<u64> {
    comments_core::line_at_character(&text, offset)
}

impl From<comments_core::FileComment> for FileComment {
    fn from(comment: comments_core::FileComment) -> Self {
        Self {
            id: comment.id,
            session_id: comment.session_id,
            path: comment.path,
            body: comment.body,
            is_open: comment.is_open,
            anchor: comment.anchor,
            start_index: comment.start_index,
            end_index: comment.end_index,
            author: comment.author,
            created_at: comment.created_at,
            updated_at_micros: comment.updated_at_micros,
        }
    }
}

impl From<FileComment> for comments_core::FileComment {
    fn from(comment: FileComment) -> Self {
        Self {
            id: comment.id,
            session_id: comment.session_id,
            path: comment.path,
            body: comment.body,
            is_open: comment.is_open,
            anchor: comment.anchor,
            start_index: comment.start_index,
            end_index: comment.end_index,
            author: comment.author,
            created_at: comment.created_at,
            updated_at_micros: comment.updated_at_micros,
        }
    }
}

/// The 0-based character range (`[start, end]`) of `text`'s 1-based `line`, without its line
/// break, as a comment's range counts; `None` past the last line.
#[must_use]
#[uniffi::export]
pub fn line_character_range(text: String, line: u64) -> Option<Vec<u64>> {
    comments_core::line_character_range(&text, line).map(|(start, end)| vec![start, end])
}

/// A comment on a file and the line it starts on.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct FileCommentLine {
    /// The 1-based line; `None` when the comment has no position in the current text.
    pub line: Option<u64>,
    /// The comment.
    pub comment: FileComment,
    /// On an HTML file, which copy of its anchor text (0-based, in rendered order) the preview
    /// highlights; `None` for other files.
    #[uniffi(default)]
    pub html_occurrence: Option<u64>,
}

/// The comments on `path`, open and sent, each with the line of `text` it starts on (an open
/// one follows its moved anchor), in file order.
#[must_use]
#[uniffi::export]
pub fn file_comment_lines(
    comments: Vec<FileComment>,
    path: String,
    text: String,
) -> Vec<FileCommentLine> {
    let comments: Vec<comments_core::FileComment> = comments.into_iter().map(Into::into).collect();
    comments_core::file_comment_lines(&comments, &path, &text)
        .into_iter()
        .map(|(line, comment)| FileCommentLine {
            line,
            html_occurrence: html_comments::comment_html_occurrence(&comment, &text),
            comment: comment.into(),
        })
        .collect()
}

/// The comments the Inbox lists: open, by someone other than `viewer_id`, unseen; newest first.
#[must_use]
#[uniffi::export]
pub fn comment_inbox(
    comments: Vec<FileComment>,
    seen_ids: Vec<String>,
    viewer_id: Option<String>,
) -> Vec<FileComment> {
    let comments: Vec<comments_core::FileComment> = comments.into_iter().map(Into::into).collect();
    let seen: BTreeSet<String> = seen_ids.into_iter().collect();
    comments_core::comment_inbox(&comments, &seen, viewer_id.as_deref())
        .into_iter()
        .map(Into::into)
        .collect()
}

/// `report` within the inclusive UTC days `since..=until`; `None` is open-ended.
#[must_use]
#[uniffi::export]
pub fn usage_window(
    report: UsageReport,
    since: Option<String>,
    until: Option<String>,
) -> UsageWindow {
    usage_core::usage_window(&report, since.as_deref(), until.as_deref())
}

/// The UTC day of `now` (Unix seconds), `YYYY-MM-DD`.
#[must_use]
#[uniffi::export]
pub fn usage_day(now: i64) -> String {
    usage_core::utc_day(now)
}

#[uniffi::export]
impl ClientCore {
    /// `session_id`'s latest agent reply or error, from its newest items.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the history read's errors.
    pub async fn latest_output(
        &self,
        session_id: String,
    ) -> Result<Option<LatestOutput>, CoreError> {
        self.sessions()
            .latest_output(&session_id)
            .await
            .map_err(CoreError::from)
    }

    /// Leaves a comment on the character range `start_index..end_index` of `path`.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`; `InvalidInput` for an empty comment or a
    /// reversed range; the write errors.
    pub async fn add_session_comment(
        &self,
        session_id: String,
        path: String,
        body: String,
        start_index: u64,
        end_index: u64,
        anchor: Option<String>,
    ) -> Result<FileComment, CoreError> {
        let comment = comments_core::NewFileComment {
            path,
            body,
            start_index,
            end_index,
            anchor,
        };
        self.sessions()
            .add_session_comment(&session_id, &comment)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// Edits a comment's text (`body`), resolves it (`open` false) or reopens it (`open` true).
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`; `InvalidInput` for an empty comment or no
    /// change; the write errors (only the author may edit the text).
    pub async fn update_session_comment(
        &self,
        session_id: String,
        comment_id: String,
        body: Option<String>,
        open: Option<bool>,
    ) -> Result<FileComment, CoreError> {
        let update = comments_core::CommentUpdate { body, open };
        self.sessions()
            .update_session_comment(&session_id, &comment_id, &update)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// Deletes a comment.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`; the write errors (only the author may).
    pub async fn delete_session_comment(
        &self,
        session_id: String,
        comment_id: String,
    ) -> Result<(), CoreError> {
        self.sessions()
            .delete_session_comment(&session_id, &comment_id)
            .await
            .map_err(CoreError::from)
    }

    /// Sends comments to the agent as one message (the web's "Address All"), marking them
    /// sent; when the message fails they are reopened.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`; `InvalidInput` without comments; the write
    /// and send errors.
    pub async fn send_comments_to_agent(
        &self,
        session_id: String,
        comment_ids: Vec<String>,
    ) -> Result<MessageSent, CoreError> {
        let sent = self
            .sessions()
            .send_comments_to_agent(&session_id, &comment_ids)
            .await
            .map_err(CoreError::from)?;
        Ok(MessageSent {
            queued: sent.submission.queued,
            item_id: sent.submission.item_id,
            pending_id: sent.submission.pending_id,
            draft: sent.draft,
        })
    }

    /// Every comment on `session_id`'s files.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`; the read errors; `MalformedResponse`.
    pub async fn session_comments(
        &self,
        session_id: String,
    ) -> Result<Vec<FileComment>, CoreError> {
        self.sessions()
            .session_comments(&session_id)
            .await
            .map(|comments| comments.into_iter().map(Into::into).collect())
            .map_err(CoreError::from)
    }

    /// Sends `text` alone to a session from outside its conversation (the Inbox's reply): no
    /// open stream needed, and the composer's draft and staged files are left alone.
    ///
    /// # Errors
    ///
    /// As `send_message`, less the stream-not-ready error.
    pub async fn send_reply(
        &self,
        session_id: String,
        text: String,
    ) -> Result<MessageSent, CoreError> {
        let sent = self
            .sessions()
            .send_reply(&session_id, &text)
            .await
            .map_err(CoreError::from)?;
        Ok(MessageSent {
            queued: sent.submission.queued,
            item_id: sent.submission.item_id,
            pending_id: sent.submission.pending_id,
            draft: sent.draft,
        })
    }

    /// The caller's spend.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors and `MalformedResponse`.
    pub async fn usage_report(&self) -> Result<UsageReport, CoreError> {
        self.sessions()
            .usage_report()
            .await
            .map_err(CoreError::from)
    }
}
