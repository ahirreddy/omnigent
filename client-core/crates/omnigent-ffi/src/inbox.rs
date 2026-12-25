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
use crate::macros::{export_fns, ffi_records, mirror_enum, session_methods, struct_from, u32_of};

mirror_enum! {
    pub enum InboxDismissReason => InboxResolution {
        AlreadyDone, Useful, NotRelevant, Incorrect, NotNow,
    }
}

ffi_records! {
    pub struct FileCommentLine {
        line: Option<u64>, comment: FileComment, ?html_occurrence: Option<u64>,
    }
    [Clone, Copy, PartialEq, Eq]
    pub struct HtmlSourceRange { start_index: u64, end_index: u64 }
    pub struct InboxLinkRecord { title: String, session_id: Option<String>, web_url: Option<String> }
    pub struct InboxChartMarkerRecord { at: String, label: String }
    [Clone, PartialEq]
    pub struct InboxChartRecord {
        is_bar: bool, title: String, unit: Option<String>, labels: Vec<String>,
        series: Vec<InboxChartSeriesRecord>, highlight_from: Option<String>,
        highlight_to: Option<String>, markers: Vec<InboxChartMarkerRecord>,
        source_label: Option<String>, source_url: Option<String>,
    }
    [Clone, PartialEq]
    pub struct AgentInboxItemRecord {
        id: String, source_session_id: String, agent_id: String, kind: String,
        kind_label: String, title: String, body_md: String, preview: String,
        links: Vec<InboxLinkRecord>, actions: Vec<InboxActionRecord>,
        charts: Vec<InboxChartRecord>, is_unread: bool, is_open: bool, created_at: i64,
    }
    [Clone, PartialEq]
    pub struct AgentInboxPageRecord {
        items: Vec<AgentInboxItemRecord>, next_cursor: Option<String>,
        unread_count: u64, unread_count_capped: bool,
    }
    [Clone, PartialEq]
    pub struct AgentInboxUpdateRecord {
        item: AgentInboxItemRecord, unread_count: u64, unread_count_capped: bool,
    }
    pub struct InboxDismissOption { reason: InboxDismissReason, label: String }
    pub struct AutomationFailureRecord {
        task_id: String, task_name: String, run_id: String, reason: String, at: i64,
    }
    pub struct AutomationFailurePageRecord {
        failures: Vec<AutomationFailureRecord>, next_cursor: Option<String>,
    }
    pub struct AdvisorSettingsRecord {
        workspace_enabled: bool, user_enabled: bool, enabled: bool,
        can_manage_workspace: bool, agent_id: Option<String>, shows_on: bool,
    }
    pub struct AdvisorRunsRecord { started: u32, summary: String }
}

impl From<InboxChart> for InboxChartRecord {
    fn from(c: InboxChart) -> Self {
        let (highlight_from, highlight_to) = c.highlight.unzip();
        let (source_label, source_url) = c.source.map_or((None, None), |(l, u)| (Some(l), u));
        Self {
            is_bar: c.is_bar,
            title: c.title,
            unit: c.unit,
            labels: c.labels,
            series: c.series,
            highlight_from,
            highlight_to,
            markers: c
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
    pre(i): {
        is_unread: i.is_unread(), is_open: i.is_open(),
        preview: items_core::inbox_item_preview(&i.body_md),
        kind_label: items_core::inbox_item_kind_label(&i.kind).to_owned(),
    },
    set(i): {
        links: i.links.into_iter().map(|link| {
            let title = link.title();
            let (session_id, web_url) = match link.target {
                Some(InboxLinkTarget::Session(id)) => (Some(id), None),
                Some(InboxLinkTarget::Web(url)) => (None, Some(url)),
                None => (None, None),
            };
            InboxLinkRecord { title, session_id, web_url }
        }).collect(),
    },
});
struct_from!(AgentInboxPage => AgentInboxPageRecord {
    same: [next_cursor, unread_count, unread_count_capped], vec_into: [items],
});
struct_from!(AgentInboxUpdate => AgentInboxUpdateRecord {
    same: [unread_count, unread_count_capped], into: [item],
});
struct_from!(AutomationFailurePage => AutomationFailurePageRecord {
    same: [next_cursor],
    set(p): {
        failures: p.failures.into_iter().map(|f| AutomationFailureRecord {
            reason: f.reason(), at: f.at(), task_id: f.task_id, task_name: f.task_name, run_id: f.run_id,
        }).collect(),
    },
});
struct_from!(AdvisorSettings => AdvisorSettingsRecord {
    same: [workspace_enabled, user_enabled, enabled, can_manage_workspace, agent_id],
    pre(s): { shows_on: s.shows_on() },
});
struct_from!(AdvisorRuns => AdvisorRunsRecord {
    pre(r): { started: u32_of(r.started.len()), summary: r.summary() },
});

export_fns! {
    fn file_comment_lines(comments: Vec<FileComment>, path: String, text: String) -> Vec<FileCommentLine>
        => comments_core::file_comment_lines(&comments, &path, &text).into_iter().map(|(line, comment)| FileCommentLine {
            line, html_occurrence: html_comments::comment_html_occurrence(&comment, &text), comment,
        }).collect();
    fn comment_inbox(comments: Vec<FileComment>, seen_ids: Vec<String>, viewer_id: Option<String>) -> Vec<FileComment> => {
        let seen: BTreeSet<_> = seen_ids.into_iter().collect();
        comments_core::comment_inbox(&comments, &seen, viewer_id.as_deref())
    };
    fn usage_window(report: UsageReport, since: Option<String>, until: Option<String>) -> UsageWindow
        => usage_core::usage_window(&report, since.as_deref(), until.as_deref());
    fn html_source_range(source: String, selected: String, occurrence: u64) -> Option<HtmlSourceRange>
        => html_comments::html_anchor_range(&source, &selected, occurrence)
            .map(|(start_index, end_index)| HtmlSourceRange { start_index, end_index });
    fn inbox_dismiss_options() -> Vec<InboxDismissOption> => [
        InboxDismissReason::AlreadyDone, InboxDismissReason::Useful, InboxDismissReason::NotRelevant,
        InboxDismissReason::Incorrect, InboxDismissReason::NotNow,
    ].into_iter().map(|reason| InboxDismissOption { reason, label: InboxResolution::from(reason).label().to_owned() }).collect();
    fn advisor_name() -> String => advisor_core::ADVISOR_NAME.to_owned();
}

session_methods! {
    fwd latest_output(session_id: String = r) -> Option<LatestOutput>;
    async fn add_session_comment(session_id: String, path: String, body: String, start_index: u64, end_index: u64, anchor: Option<String>) -> FileComment => |s| async move {
        let c = comments_core::NewFileComment { path, body, start_index, end_index, anchor };
        s.add_session_comment(&session_id, &c).await
    };
    async fn update_session_comment(session_id: String, comment_id: String, body: Option<String>, open: Option<bool>) -> FileComment => |s| async move {
        let u = comments_core::CommentUpdate { body, open };
        s.update_session_comment(&session_id, &comment_id, &u).await
    };
    fwd delete_session_comment(session_id: String = r, comment_id: String = r) -> ();
    fwd send_comments_to_agent(session_id: String = r, comment_ids: Vec<String> = r) -> MessageSent => into;
    fwd session_comments(session_id: String = r) -> Vec<FileComment>;
    fwd send_reply(session_id: String = r, text: String = r) -> MessageSent => into;
    fwd usage_report() -> UsageReport;
    fwd session_review_comments(session_id: String = r) -> Vec<LocalReviewComment>;
    fwd add_review_comment(session_id: String = r, path: String = r, body: String = r, anchor: ReviewCommentAnchor = r) -> LocalReviewComment;
    fwd agent_inbox_items(after: Option<String> = d) -> AgentInboxPageRecord => into;
    fwd mark_inbox_read_batch(account_id: String = r, agent_id: Option<String> = d, after: Option<String> = d) -> InboxReadBatchRecord;
    fwd mark_agent_inbox_item(item_id: String = r, read: bool) -> AgentInboxUpdateRecord => into;
    async fn take_agent_inbox_action(item_id: String, index: u32) -> AgentInboxUpdateRecord
        => into |s| s.resolve_agent_inbox_item(&item_id, InboxResolution::ActionTaken(index));
    async fn dismiss_agent_inbox_item(item_id: String, reason: InboxDismissReason) -> AgentInboxUpdateRecord
        => into |s| s.resolve_agent_inbox_item(&item_id, reason.into());
    fwd automation_failures(after: Option<String> = d) -> AutomationFailurePageRecord => into;
    fwd advisor_settings() -> AdvisorSettingsRecord => into;
    fwd set_advisor_enabled(scope: AdvisorScopeRecord, enabled: bool) -> AdvisorSettingsRecord => into;
    fwd advisor_prompt() -> AdvisorPromptRecord;
    fwd save_advisor_prompt(prompt: Option<String> = d) -> AdvisorPromptRecord;
    fwd run_advisor(users: Vec<String> = r) -> AdvisorRunsRecord => into;
}
