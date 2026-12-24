//! The Inbox's file comments and inline replies, and the Usage page's report. The rules are
//! `omnigent_core::comments` and `omnigent_core::usage`.

use std::collections::BTreeSet;

use omnigent_core::comments as comments_core;
pub use omnigent_core::comments::{
    FileComment, LocalReviewComment, ReviewCommentAnchor, format_local_review_comments,
};
use omnigent_core::html_comments;
pub use omnigent_core::inbox::LatestOutput;
use omnigent_core::usage as usage_core;
pub use omnigent_core::usage::{
    CostShare, DailyCost, ModelCost, SessionUsage, UsageReport, UsageWindow, utc_day as usage_day,
};

use crate::client::{ClientCore, MessageSent};
use crate::macros::session_methods;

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
    comments_core::file_comment_lines(&comments, &path, &text)
        .into_iter()
        .map(|(line, comment)| FileCommentLine {
            line,
            html_occurrence: html_comments::comment_html_occurrence(&comment, &text),
            comment,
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
    let seen: BTreeSet<String> = seen_ids.into_iter().collect();
    comments_core::comment_inbox(&comments, &seen, viewer_id.as_deref())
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

session_methods! {
    /// `session_id`'s latest agent reply or error, from its newest items.
    async fn latest_output(session_id: String) -> Option<LatestOutput>
        => |s| s.latest_output(&session_id);
    /// Leaves a comment on the character range `start_index..end_index` of `path`.
    async fn add_session_comment(
        session_id: String,
        path: String,
        body: String,
        start_index: u64,
        end_index: u64,
        anchor: Option<String>,
    ) -> FileComment
        => |s| async move {
            let comment = comments_core::NewFileComment {
                path,
                body,
                start_index,
                end_index,
                anchor,
            };
            s.add_session_comment(&session_id, &comment).await
        };
    /// Edits a comment's text (`body`), resolves it (`open` false) or reopens it (`open` true).
    async fn update_session_comment(
        session_id: String,
        comment_id: String,
        body: Option<String>,
        open: Option<bool>,
    ) -> FileComment
        => |s| async move {
            let update = comments_core::CommentUpdate { body, open };
            s.update_session_comment(&session_id, &comment_id, &update).await
        };
    /// Deletes a comment.
    async fn delete_session_comment(session_id: String, comment_id: String) -> ()
        => |s| s.delete_session_comment(&session_id, &comment_id);
    /// Sends comments to the agent as one message, marking them sent.
    async fn send_comments_to_agent(
        session_id: String,
        comment_ids: Vec<String>,
    ) -> MessageSent
        => into |s| s.send_comments_to_agent(&session_id, &comment_ids);
    /// Every comment on `session_id`'s files.
    async fn session_comments(session_id: String) -> Vec<FileComment>
        => |s| s.session_comments(&session_id);
    /// Sends `text` alone to a session from outside its conversation (the Inbox's reply).
    async fn send_reply(session_id: String, text: String) -> MessageSent
        => into |s| s.send_reply(&session_id, &text);
    /// The caller's spend.
    async fn usage_report() -> UsageReport
        => |s| s.usage_report();
    /// The session's review comments on pull request diffs, oldest first.
    async fn session_review_comments(session_id: String) -> Vec<LocalReviewComment>
        => |s| s.session_review_comments(&session_id);
    /// Leaves a comment for the session's agent at `anchor`.
    async fn add_review_comment(
        session_id: String,
        path: String,
        body: String,
        anchor: ReviewCommentAnchor,
    ) -> LocalReviewComment
        => |s| s.add_review_comment(&session_id, &path, &body, &anchor);
}

/// A character range of a file's text.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct HtmlSourceRange {
    /// The first character, 0-based.
    pub start_index: u64,
    /// The end, exclusive.
    pub end_index: u64,
}

/// Where text selected in an HTML file's preview is in its `source`.
#[uniffi::export]
#[must_use]
pub fn html_source_range(
    source: String,
    selected: String,
    occurrence: u64,
) -> Option<HtmlSourceRange> {
    html_comments::html_anchor_range(&source, &selected, occurrence).map(
        |(start_index, end_index)| HtmlSourceRange {
            start_index,
            end_index,
        },
    )
}

#[cfg(test)]
mod tests {
    use super::{HtmlSourceRange, html_source_range};

    #[test]
    fn a_selection_maps_to_its_copy_in_the_source() {
        assert_eq!(
            html_source_range("<p>go</p><p>go</p>".into(), "go".into(), 1),
            Some(HtmlSourceRange {
                start_index: 12,
                end_index: 14
            })
        );
        assert_eq!(
            html_source_range("<p>go</p>".into(), "stay".into(), 0),
            None
        );
    }
}
