//! The Inbox's server-side feeds: items agents post for their owner and automation failures
//! that made no session. The rules are `omnigent_core::inbox_items`.

use omnigent_core::inbox_items::{
    self as core, AgentInboxItem, AgentInboxPage, AgentInboxUpdate, AutomationFailurePage,
    InboxChart, InboxLinkTarget, InboxResolution,
};
pub use omnigent_core::inbox_items::{
    InboxAction as InboxActionRecord, InboxChartSeries as InboxChartSeriesRecord,
    InboxReadBatch as InboxReadBatchRecord,
};

use crate::client::ClientCore;
use crate::macros::{map_struct, mirror_enum, session_methods};

/// A link an agent attached: a session on this server or a plain web page.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct InboxLinkRecord {
    /// The text it shows: the agent's label, else "Open session" or the reference.
    pub title: String,
    /// The session it opens.
    pub session_id: Option<String>,
    /// The web page it opens.
    pub web_url: Option<String>,
}

/// A labelled vertical line.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct InboxChartMarkerRecord {
    /// The x label it sits at.
    pub at: String,
    /// Its label.
    pub label: String,
}

/// A line or bar chart an agent attached.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct InboxChartRecord {
    /// Bars rather than lines.
    pub is_bar: bool,
    /// The caption.
    pub title: String,
    /// The values' unit.
    pub unit: Option<String>,
    /// The x labels.
    pub labels: Vec<String>,
    /// The series.
    pub series: Vec<InboxChartSeriesRecord>,
    /// A shaded band's first label.
    pub highlight_from: Option<String>,
    /// A shaded band's last label.
    pub highlight_to: Option<String>,
    /// Labelled vertical lines.
    pub markers: Vec<InboxChartMarkerRecord>,
    /// Where the numbers come from.
    pub source_label: Option<String>,
    /// A safe web link for the source.
    pub source_url: Option<String>,
}

impl From<InboxChart> for InboxChartRecord {
    fn from(chart: InboxChart) -> Self {
        let (highlight_from, highlight_to) = chart.highlight.unzip();
        let (source_label, source_url) = chart
            .source
            .map_or((None, None), |(label, url)| (Some(label), url));
        map_struct!(chart => Self {
            same: [is_bar, title, unit, labels, series],
            set: {
                highlight_from: highlight_from,
                highlight_to: highlight_to,
                markers: chart
                    .markers
                    .into_iter()
                    .map(|(at, label)| InboxChartMarkerRecord { at, label })
                    .collect(),
                source_label: source_label,
                source_url: source_url,
            },
        })
    }
}

/// An item an agent posted to its owner's Inbox.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct AgentInboxItemRecord {
    /// Id.
    pub id: String,
    /// The session whose agent posted it.
    pub source_session_id: String,
    /// That session's agent.
    pub agent_id: String,
    /// `followup`, `info` or `reminder`.
    pub kind: String,
    /// The kind's label: "Suggested follow-up", "Reminder" or "For your information".
    pub kind_label: String,
    /// Title.
    pub title: String,
    /// The body, as Markdown.
    pub body_md: String,
    /// The body's first line, for the collapsed row.
    pub preview: String,
    /// Openable links, each target once.
    pub links: Vec<InboxLinkRecord>,
    /// Actions, the first the primary one.
    pub actions: Vec<InboxActionRecord>,
    /// Charts to draw.
    pub charts: Vec<InboxChartRecord>,
    /// Not read yet.
    pub is_unread: bool,
    /// Neither done nor dismissed.
    pub is_open: bool,
    /// Posted, Unix seconds.
    pub created_at: i64,
}

impl From<AgentInboxItem> for AgentInboxItemRecord {
    fn from(item: AgentInboxItem) -> Self {
        let (is_unread, is_open) = (item.is_unread(), item.is_open());
        let preview = core::inbox_item_preview(&item.body_md);
        let kind_label = core::inbox_item_kind_label(&item.kind).to_owned();
        map_struct!(item => Self {
            same: [id, source_session_id, agent_id, kind, title, body_md, actions, created_at],
            vec_into: [charts],
            set: {
                preview: preview,
                kind_label: kind_label,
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
                        InboxLinkRecord {
                            title,
                            session_id,
                            web_url,
                        }
                    })
                    .collect(),
                is_unread: is_unread,
                is_open: is_open,
            },
        })
    }
}

/// One page of items, with the server's unread total.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct AgentInboxPageRecord {
    /// Items, newest first.
    pub items: Vec<AgentInboxItemRecord>,
    /// The next page's cursor.
    pub next_cursor: Option<String>,
    /// Every unread item, up to the server's cap.
    pub unread_count: u64,
    /// The server stopped counting: show "N+".
    pub unread_count_capped: bool,
}

impl From<AgentInboxPage> for AgentInboxPageRecord {
    fn from(page: AgentInboxPage) -> Self {
        map_struct!(page => Self {
            same: [next_cursor, unread_count, unread_count_capped],
            vec_into: [items],
        })
    }
}

/// An item after a change, with the new unread total.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct AgentInboxUpdateRecord {
    /// The item as the server now has it.
    pub item: AgentInboxItemRecord,
    /// Every unread item, up to the server's cap.
    pub unread_count: u64,
    /// The server stopped counting.
    pub unread_count_capped: bool,
}

impl From<AgentInboxUpdate> for AgentInboxUpdateRecord {
    fn from(update: AgentInboxUpdate) -> Self {
        map_struct!(update => Self {
            same: [unread_count, unread_count_capped],
            into: [item],
        })
    }
}

mirror_enum! {
    /// Why an item is dismissed: the Dismiss menu's reasons.
    pub enum InboxDismissReason => InboxResolution {
        AlreadyDone, Useful, NotRelevant, Incorrect, NotNow,
    }
}

/// A Dismiss menu entry.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct InboxDismissOption {
    /// The reason sent.
    pub reason: InboxDismissReason,
    /// The menu's label.
    pub label: String,
}

/// The Dismiss menu, in the web's order.
#[must_use]
#[uniffi::export]
pub fn inbox_dismiss_options() -> Vec<InboxDismissOption> {
    [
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
    .collect()
}

/// The latest run of an automation that failed before it made a session.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct AutomationFailureRecord {
    /// The automation.
    pub task_id: String,
    /// Its name.
    pub task_name: String,
    /// The failed run.
    pub run_id: String,
    /// Where it stopped and why: "Host · The host was offline.".
    pub reason: String,
    /// When it ended, else when it was due, Unix seconds.
    pub at: i64,
}

/// One page of automation failures; it can be empty and still continue.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct AutomationFailurePageRecord {
    /// One failure per automation.
    pub failures: Vec<AutomationFailureRecord>,
    /// The next page's cursor.
    pub next_cursor: Option<String>,
}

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

session_methods! {
    /// A page of the caller's open agent-posted items.
    async fn agent_inbox_items(after: Option<String>) -> AgentInboxPageRecord
        => into |s| s.agent_inbox_items(after.as_deref());
    /// Marks a bounded batch for this account, optionally limited to one posting agent.
    async fn mark_inbox_read_batch(
        account_id: String,
        agent_id: Option<String>,
        after: Option<String>,
    ) -> InboxReadBatchRecord
        => |s| s.mark_inbox_read_batch(&account_id, agent_id.as_deref(), after.as_deref());
    /// Marks an open item read or unread.
    async fn mark_agent_inbox_item(item_id: String, read: bool) -> AgentInboxUpdateRecord
        => into |s| s.mark_agent_inbox_item(&item_id, read);
    /// Records that the item's action at `index` was taken, which marks it done.
    async fn take_agent_inbox_action(item_id: String, index: u32) -> AgentInboxUpdateRecord
        => into |s| s.resolve_agent_inbox_item(&item_id, InboxResolution::ActionTaken(index));
    /// Dismisses an item for a reason ("Already done" marks it done).
    async fn dismiss_agent_inbox_item(
        item_id: String,
        reason: InboxDismissReason,
    ) -> AgentInboxUpdateRecord
        => into |s| s.resolve_agent_inbox_item(&item_id, reason.into());
    /// A page of automation failures that made no session.
    async fn automation_failures(after: Option<String>) -> AutomationFailurePageRecord
        => into |s| s.automation_failures(after.as_deref());
}
