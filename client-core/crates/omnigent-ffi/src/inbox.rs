//! Inbox feeds, file comments, usage reports, and Omni Advisor controls.

use std::collections::BTreeSet;

use omnigent_core::comments as comments_core;
pub use omnigent_core::comments::{
    FileComment, LocalReviewComment, ReviewCommentAnchor, format_local_review_comments,
};
use omnigent_core::html_comments;
pub use omnigent_core::inbox::LatestOutput;
use omnigent_core::inbox_items::{
    self as items_core, AgentInboxItem, AgentInboxPage, AgentInboxUpdate, AutomationFailurePage,
    InboxChart, InboxLinkTarget, InboxResolution,
};
pub use omnigent_core::inbox_items::{
    InboxAction as InboxActionRecord, InboxChartSeries as InboxChartSeriesRecord,
    InboxReadBatch as InboxReadBatchRecord,
};
use omnigent_core::proactive_agent::{self as advisor_core, AdvisorRuns, AdvisorSettings};
pub use omnigent_core::proactive_agent::{
    AdvisorPrompt as AdvisorPromptRecord, AdvisorScope as AdvisorScopeRecord,
};
use omnigent_core::usage as usage_core;
pub use omnigent_core::usage::{
    CostShare, DailyCost, ModelCost, SessionUsage, UsageReport, UsageWindow, utc_day as usage_day,
};

use crate::client::{ClientCore, MessageSent};
use crate::macros::{export_fns, ffi_records, mirror_enum, session_methods, struct_from};

mirror_enum! {
    /// Reasons an agent inbox item can be dismissed.
    pub enum InboxDismissReason => InboxResolution {
        AlreadyDone, Useful, NotRelevant, Incorrect, NotNow,
    }
}

ffi_records! {
    /// A file comment and the line it anchors to.
    pub struct FileCommentLine {
        line: Option<u64>, comment: FileComment,
        #[uniffi(default)] html_occurrence: Option<u64>,
    }
    /// A 0-based character range within HTML source text.
    [Clone, Copy, PartialEq, Eq]
    pub struct HtmlSourceRange { start_index: u64, end_index: u64 }
    /// A link attached to an agent inbox item.
    pub struct InboxLinkRecord {
        title: String, session_id: Option<String>, web_url: Option<String>,
    }
    /// A labelled vertical line on an inbox chart.
    pub struct InboxChartMarkerRecord { at: String, label: String }
    /// A line or bar chart attached to an agent inbox item.
    [Clone, PartialEq]
    pub struct InboxChartRecord {
        is_bar: bool, title: String, unit: Option<String>, labels: Vec<String>,
        series: Vec<InboxChartSeriesRecord>, highlight_from: Option<String>,
        highlight_to: Option<String>, markers: Vec<InboxChartMarkerRecord>,
        source_label: Option<String>, source_url: Option<String>,
    }
    /// An item an agent posted to its owner's Inbox.
    [Clone, PartialEq]
    pub struct AgentInboxItemRecord {
        id: String, source_session_id: String, agent_id: String, kind: String,
        kind_label: String, title: String, body_md: String, preview: String,
        links: Vec<InboxLinkRecord>, actions: Vec<InboxActionRecord>,
        charts: Vec<InboxChartRecord>, is_unread: bool, is_open: bool, created_at: i64,
    }
    /// One page of agent inbox items and the unread total.
    [Clone, PartialEq]
    pub struct AgentInboxPageRecord {
        items: Vec<AgentInboxItemRecord>, next_cursor: Option<String>,
        unread_count: u64, unread_count_capped: bool,
    }
    /// Updated agent inbox item and unread total.
    [Clone, PartialEq]
    pub struct AgentInboxUpdateRecord {
        item: AgentInboxItemRecord, unread_count: u64, unread_count_capped: bool,
    }
    /// One option in the Inbox Dismiss menu.
    pub struct InboxDismissOption { reason: InboxDismissReason, label: String }
    /// Latest automation run that failed before creating a session.
    pub struct AutomationFailureRecord {
        task_id: String, task_name: String, run_id: String, reason: String, at: i64,
    }
    /// One page of automation failures without sessions.
    pub struct AutomationFailurePageRecord {
        failures: Vec<AutomationFailureRecord>, next_cursor: Option<String>,
    }
    /// Omni Advisor settings for the caller and workspace.
    pub struct AdvisorSettingsRecord {
        workspace_enabled: bool, user_enabled: bool, enabled: bool,
        can_manage_workspace: bool, agent_id: Option<String>, shows_on: bool,
    }
    /// Result of running Omni Advisor now.
    pub struct AdvisorRunsRecord { started: u32, summary: String }
}

impl From<InboxChart> for InboxChartRecord {
    fn from(chart: InboxChart) -> Self {
        let (highlight_from, highlight_to) = chart.highlight.unzip();
        let (source_label, source_url) = chart
            .source
            .map_or((None, None), |(label, url)| (Some(label), url));
        Self {
            is_bar: chart.is_bar,
            title: chart.title,
            unit: chart.unit,
            labels: chart.labels,
            series: chart.series,
            highlight_from,
            highlight_to,
            markers: chart
                .markers
                .into_iter()
                .map(|(at, label)| InboxChartMarkerRecord { at, label })
                .collect(),
            source_label,
            source_url,
        }
    }
}

struct_from!(AgentInboxItem => AgentInboxItemRecord {
    same: [id, source_session_id, agent_id, kind, title, body_md, actions, created_at],
    vec_into: [charts],
    pre(item): {
        is_unread: item.is_unread(),
        is_open: item.is_open(),
        preview: items_core::inbox_item_preview(&item.body_md),
        kind_label: items_core::inbox_item_kind_label(&item.kind).to_owned(),
    },
    set(item): {
        links: item
            .links
            .into_iter()
            .map(|link| {
                let title = link.title();
                let (session_id, web_url) = match link.target {
                    Some(InboxLinkTarget::Session(id)) => (Some(id), None),
                    Some(InboxLinkTarget::Web(url)) => (None, Some(url)),
                    None => (None, None),
                };
                InboxLinkRecord { title, session_id, web_url }
            })
            .collect(),
    },
});

struct_from!(AgentInboxPage => AgentInboxPageRecord {
    same: [next_cursor, unread_count, unread_count_capped], vec_into: [items],
});
struct_from!(AgentInboxUpdate => AgentInboxUpdateRecord {
    same: [unread_count, unread_count_capped], into: [item],
});

impl From<AutomationFailurePage> for AutomationFailurePageRecord {
    fn from(page: AutomationFailurePage) -> Self {
        Self {
            failures: page
                .failures
                .into_iter()
                .map(|failure| AutomationFailureRecord {
                    reason: failure.reason(),
                    at: failure.at(),
                    task_id: failure.task_id,
                    task_name: failure.task_name,
                    run_id: failure.run_id,
                })
                .collect(),
            next_cursor: page.next_cursor,
        }
    }
}

struct_from!(AdvisorSettings => AdvisorSettingsRecord {
    same: [workspace_enabled, user_enabled, enabled, can_manage_workspace, agent_id],
    pre(settings): { shows_on: settings.shows_on() },
});

impl From<AdvisorRuns> for AdvisorRunsRecord {
    fn from(runs: AdvisorRuns) -> Self {
        Self {
            started: u32::try_from(runs.started.len()).unwrap_or(u32::MAX),
            summary: runs.summary(),
        }
    }
}

export_fns! {
    /// Returns the 0-based character range of `text`'s 1-based `line`.
    fn line_character_range(text: String, line: u64) -> Option<Vec<u64>>
        => comments_core::line_character_range(&text, line).map(|(start, end)| vec![start, end]);
    /// Resolves current line numbers for comments on `path`.
    fn file_comment_lines(
        comments: Vec<FileComment>,
        path: String,
        text: String,
    ) -> Vec<FileCommentLine> => comments_core::file_comment_lines(&comments, &path, &text)
        .into_iter()
        .map(|(line, comment)| FileCommentLine {
            line,
            html_occurrence: html_comments::comment_html_occurrence(&comment, &text),
            comment,
        })
        .collect();
    /// Filters unseen open file comments for the Inbox.
    fn comment_inbox(
        comments: Vec<FileComment>,
        seen_ids: Vec<String>,
        viewer_id: Option<String>,
    ) -> Vec<FileComment> => {
        let seen: BTreeSet<String> = seen_ids.into_iter().collect();
        comments_core::comment_inbox(&comments, &seen, viewer_id.as_deref())
    };
    /// Slices `report` to the inclusive UTC date window `since..=until`.
    fn usage_window(
        report: UsageReport,
        since: Option<String>,
        until: Option<String>,
    ) -> UsageWindow => usage_core::usage_window(&report, since.as_deref(), until.as_deref());
    /// Maps an HTML preview selection back to its character range in `source`.
    fn html_source_range(
        source: String,
        selected: String,
        occurrence: u64,
    ) -> Option<HtmlSourceRange> => html_comments::html_anchor_range(&source, &selected, occurrence)
        .map(|(start_index, end_index)| HtmlSourceRange { start_index, end_index });
    /// Lists Inbox dismiss options in display order.
    fn inbox_dismiss_options() -> Vec<InboxDismissOption> => [
        InboxDismissReason::AlreadyDone,
        InboxDismissReason::Useful,
        InboxDismissReason::NotRelevant,
        InboxDismissReason::Incorrect,
        InboxDismissReason::NotNow,
    ]
    .into_iter()
    .map(|reason| InboxDismissOption {
        reason,
        label: InboxResolution::from(reason).label().to_owned(),
    })
    .collect();
    /// Returns the display name of Omni Advisor.
    fn advisor_name() -> String => advisor_core::ADVISOR_NAME.to_owned();
}

session_methods! {
    /// Reads `session_id`'s latest agent reply or error.
    fwd latest_output(session_id: String = r) -> Option<LatestOutput>;
    /// Adds a comment on a character range of `path`.
    async fn add_session_comment(
        session_id: String,
        path: String,
        body: String,
        start_index: u64,
        end_index: u64,
        anchor: Option<String>,
    ) -> FileComment => |s| async move {
        let comment = comments_core::NewFileComment { path, body, start_index, end_index, anchor };
        s.add_session_comment(&session_id, &comment).await
    };
    /// Edits, resolves, or reopens a file comment.
    async fn update_session_comment(
        session_id: String,
        comment_id: String,
        body: Option<String>,
        open: Option<bool>,
    ) -> FileComment => |s| async move {
        let update = comments_core::CommentUpdate { body, open };
        s.update_session_comment(&session_id, &comment_id, &update).await
    };
    /// Deletes a file comment.
    fwd delete_session_comment(session_id: String = r, comment_id: String = r) -> ();
    /// Sends selected comments to the agent as one message.
    fwd send_comments_to_agent(session_id: String = r, comment_ids: Vec<String> = r) -> MessageSent => into;
    /// Lists all file comments for `session_id`.
    fwd session_comments(session_id: String = r) -> Vec<FileComment>;
    /// Sends a standalone reply to `session_id` from the Inbox.
    fwd send_reply(session_id: String = r, text: String = r) -> MessageSent => into;
    /// Reads the caller's usage report.
    fwd usage_report() -> UsageReport;
    /// Lists local pull request review comments for `session_id`.
    fwd session_review_comments(session_id: String = r) -> Vec<LocalReviewComment>;
    /// Adds a pull request review comment at `anchor`.
    fwd add_review_comment(
        session_id: String = r,
        path: String = r,
        body: String = r,
        anchor: ReviewCommentAnchor = r,
    ) -> LocalReviewComment;
    /// Lists a page of open agent inbox items.
    fwd agent_inbox_items(after: Option<String> = d) -> AgentInboxPageRecord => into;
    /// Marks a bounded batch of inbox items read.
    fwd mark_inbox_read_batch(
        account_id: String = r,
        agent_id: Option<String> = d,
        after: Option<String> = d,
    ) -> InboxReadBatchRecord;
    /// Marks one agent inbox item read or unread.
    fwd mark_agent_inbox_item(item_id: String = r, read: bool) -> AgentInboxUpdateRecord => into;
    /// Records that an agent inbox item's action at `index` was taken.
    async fn take_agent_inbox_action(item_id: String, index: u32) -> AgentInboxUpdateRecord
        => into |s| s.resolve_agent_inbox_item(&item_id, InboxResolution::ActionTaken(index));
    /// Dismisses an agent inbox item with `reason`.
    async fn dismiss_agent_inbox_item(
        item_id: String,
        reason: InboxDismissReason,
    ) -> AgentInboxUpdateRecord
        => into |s| s.resolve_agent_inbox_item(&item_id, reason.into());
    /// Lists a page of automation failures without sessions.
    fwd automation_failures(after: Option<String> = d) -> AutomationFailurePageRecord => into;
    /// Reads the caller's advisor settings.
    fwd advisor_settings() -> AdvisorSettingsRecord => into;
    /// Enables or disables the advisor for the caller or workspace.
    fwd set_advisor_enabled(scope: AdvisorScopeRecord, enabled: bool) -> AdvisorSettingsRecord => into;
    /// Reads the advisor prompt.
    fwd advisor_prompt() -> AdvisorPromptRecord;
    /// Saves or clears the advisor prompt.
    fwd save_advisor_prompt(prompt: Option<String> = d) -> AdvisorPromptRecord;
    /// Triggers advisor runs for `users`.
    fwd run_advisor(users: Vec<String> = r) -> AdvisorRunsRecord => into;
}
