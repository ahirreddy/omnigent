//! Sidebar Inbox badge feeds, file comments, reply previews, and Omni Advisor settings.

use std::collections::BTreeSet;

use omnigent_core::comments as comments_core;
pub use omnigent_core::comments::{
    FileComment, LocalReviewComment, ReviewCommentAnchor, format_local_review_comments,
};
use omnigent_core::html_comments;
pub use omnigent_core::inbox::LatestOutput;
pub use omnigent_core::inbox_items::{
    AgentInboxUnread as AgentInboxUnreadRecord, AutomationFailure as AutomationFailureRecord,
    AutomationFailurePage as AutomationFailurePageRecord,
};
pub use omnigent_core::proactive_agent::{
    AdvisorPrompt as AdvisorPromptRecord, AdvisorScope as AdvisorScopeRecord,
};
use omnigent_core::proactive_agent::{AdvisorRuns, AdvisorSettings};

use crate::client::{ClientCore, MessageSent};
use crate::macros::{export_fns, ffi_records, session_methods, struct_from, u32_of};

ffi_records! {
    pub struct FileCommentLine {
        line: Option<u64>, comment: FileComment, ?html_occurrence: Option<u64>,
    }
    [Clone, Copy, PartialEq, Eq]
    pub struct HtmlSourceRange { start_index: u64, end_index: u64 }
    pub struct AdvisorSettingsRecord {
        workspace_enabled: bool, user_enabled: bool, enabled: bool,
        can_manage_workspace: bool, agent_id: Option<String>, shows_on: bool,
    }
    pub struct AdvisorRunsRecord { started: u32, summary: String }
}

struct_from! {
    AdvisorSettings => AdvisorSettingsRecord {
        same: [workspace_enabled, user_enabled, enabled, can_manage_workspace, agent_id],
        pre(s): { shows_on: s.shows_on() },
    };
    AdvisorRuns => AdvisorRunsRecord {
        pre(r): { started: u32_of(r.started.len()), summary: r.summary() },
    };
}

export_fns! {
    fn file_comment_lines(comments: Vec<FileComment>, path: String, text: String) -> Vec<FileCommentLine>
        => comments_core::file_comment_lines(&comments, &path, &text).into_iter().map(|(line, comment)| FileCommentLine {
            line, html_occurrence: html_comments::comment_html_occurrence(&comment, &text), comment,
        }).collect();
    fn comment_inbox(comments: Vec<FileComment>, seen_ids: Vec<String>, viewer_id: Option<String>) -> Vec<FileComment> => {
        let seen: BTreeSet<_> = seen_ids.into_iter().collect();
        comments_core::comment_inbox(&comments, &seen, viewer_id.as_deref())
    };
    fn html_source_range(source: String, selected: String, occurrence: u64) -> Option<HtmlSourceRange>
        => html_comments::html_anchor_range(&source, &selected, occurrence)
            .map(|(start_index, end_index)| HtmlSourceRange { start_index, end_index });
}

session_methods! {
    fwd latest_output(session_id: String = r) -> Option<LatestOutput>;
    async fn add_session_comment(session_id: String, path: String, body: String, start_index: u64, end_index: u64, anchor: Option<String>) -> FileComment => |s| async move {
        s.add_session_comment(&session_id, &comments_core::NewFileComment { path, body, start_index, end_index, anchor }).await
    };
    async fn update_session_comment(session_id: String, comment_id: String, body: Option<String>, open: Option<bool>) -> FileComment => |s| async move {
        s.update_session_comment(&session_id, &comment_id, &comments_core::CommentUpdate { body, open }).await
    };
    fwd delete_session_comment(session_id: String = r, comment_id: String = r) -> ();
    fwd send_comments_to_agent(session_id: String = r, comment_ids: Vec<String> = r) -> MessageSent => into;
    fwd session_comments(session_id: String = r) -> Vec<FileComment>;
    fwd session_review_comments(session_id: String = r) -> Vec<LocalReviewComment>;
    fwd add_review_comment(session_id: String = r, path: String = r, body: String = r, anchor: ReviewCommentAnchor = r) -> LocalReviewComment;
    fwd agent_inbox_unread() -> AgentInboxUnreadRecord;
    fwd automation_failures(after: Option<String> = d) -> AutomationFailurePageRecord;
    fwd advisor_settings() -> AdvisorSettingsRecord => into;
    fwd set_advisor_enabled(scope: AdvisorScopeRecord, enabled: bool) -> AdvisorSettingsRecord => into;
    fwd advisor_prompt() -> AdvisorPromptRecord;
    fwd save_advisor_prompt(prompt: Option<String> = d) -> AdvisorPromptRecord;
    fwd run_advisor(users: Vec<String> = r) -> AdvisorRunsRecord => into;
}
