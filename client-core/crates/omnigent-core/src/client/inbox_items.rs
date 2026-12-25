//! The Inbox's server-side feeds beside the sessions.

use std::collections::BTreeSet;

use serde_json::{Map, Value, json};
use url::Url;

use super::automations::{AutomationRunStatus, describe_run_failure};
use super::json::Obj;
use super::requests::{cursor_query, invalid_identifier, uncertain_ack};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

const ITEMS_PATH: &str = "/v1/inbox/items";
const AUTOMATION_INBOX_PATH: &str = "/v1/scheduled-tasks/inbox";
/// Items and failures per page, as the web asks.
pub const INBOX_PAGE_SIZE: u32 = 50;
const OPEN_STATUSES: [&str; 2] = ["unread", "read"];
const PREVIEW_CHARS: usize = 200;
const MAX_CHART_SERIES: usize = 4;
const MAX_CHART_LABELS: usize = 60;
const MAX_CHART_MARKERS: usize = 3;

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct InboxLink => "A reference an agent attached to an item." {
        pub target: Option<InboxLinkTarget>, pub label: Option<String>, pub reference: String,
    }
}

client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)] pub enum InboxLinkTarget => "Where an item's link goes." {
        Session(String), Web(String),
    }
}

impl InboxLink {
    /// The text the link shows: its label, else "Open session" or the reference.
    #[must_use]
    pub fn title(&self) -> String {
        match (&self.label, &self.target) {
            (Some(label), _) => label.clone(),
            (None, Some(InboxLinkTarget::Session(_))) => "Open session".to_owned(),
            (None, _) => self.reference.clone(),
        }
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "InboxActionRecord"))] pub struct InboxAction => "Action button opening a session with a draft prompt." {
        pub label: String, pub prompt: String,
    }
    #[derive(Debug, Clone, PartialEq)] pub struct InboxChart => "A line or bar chart an agent attached (the server's `InboxChartV1`)." {
        pub is_bar: bool, pub title: String, pub unit: Option<String>, pub labels: Vec<String>,
        pub series: Vec<InboxChartSeries>, pub highlight: Option<(String, String)>,
        pub markers: Vec<(String, String)>, pub source: Option<(String, Option<String>)>,
    }
    #[derive(Debug, Clone, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "InboxChartSeriesRecord"))] pub struct InboxChartSeries => "One series of an [`InboxChart`]." {
        pub name: String, pub values: Vec<Option<f64>>, pub emphasis: bool,
    }
    #[derive(Debug, Clone, PartialEq)] pub struct AgentInboxItem => "An item an agent posted to its owner's Inbox." {
        pub id: String, pub source_session_id: String, pub agent_id: String, pub kind: String,
        pub title: String, pub body_md: String, pub links: Vec<InboxLink>,
        pub actions: Vec<InboxAction>, pub charts: Vec<InboxChart>, pub status: String, pub created_at: i64,
    }
}

impl AgentInboxItem {
    /// Not read yet.
    #[must_use]
    pub fn is_unread(&self) -> bool {
        self.status == "unread"
    }

    /// Still open: neither done nor dismissed.
    #[must_use]
    pub fn is_open(&self) -> bool {
        OPEN_STATUSES.contains(&self.status.as_str())
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq)] pub struct AgentInboxPage => "One page of the caller's items, with the server's unread total." {
        pub items: Vec<AgentInboxItem>, pub next_cursor: Option<String>,
        pub unread_count: u64, pub unread_count_capped: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, serde::Deserialize)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "InboxReadBatchRecord"))] pub struct InboxReadBatch => "Changes made in one mark-read batch." {
        pub marked_ids: Vec<String>, pub next_cursor: Option<String>,
        pub unread_count: u64, #[serde(default)] pub unread_count_capped: bool,
    }
    #[derive(Debug, Clone, PartialEq)] pub struct AgentInboxUpdate => "The item after a change, with the server's new unread total." {
        pub item: AgentInboxItem, pub unread_count: u64, pub unread_count_capped: bool,
    }
}

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum InboxResolution => "How an item is resolved." {
        ActionTaken(u32), AlreadyDone, Useful, NotRelevant, Incorrect, NotNow,
    }
}

impl InboxResolution {
    /// The Dismiss menu's reasons, in menu order.
    pub const DISMISS_REASONS: [Self; 5] = [
        Self::AlreadyDone,
        Self::Useful,
        Self::NotRelevant,
        Self::Incorrect,
        Self::NotNow,
    ];

    const fn meta(self) -> (&'static str, &'static str) {
        match self {
            Self::ActionTaken(_) => ("action_taken", "Action taken"),
            Self::AlreadyDone => ("already_done", "Already done"),
            Self::Useful => ("useful", "Useful, no action needed"),
            Self::NotRelevant => ("not_relevant", "Not relevant"),
            Self::Incorrect => ("incorrect", "Incorrect"),
            Self::NotNow => ("not_now", "Not now"),
        }
    }

    /// The server's value.
    #[must_use]
    pub const fn wire(self) -> &'static str {
        self.meta().0
    }

    /// The Dismiss menu's label; an action's own label names it instead.
    #[must_use]
    pub const fn label(self) -> &'static str {
        self.meta().1
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct AutomationFailure => "The latest run of an automation that failed before it made a session." {
        pub task_id: String, pub task_name: String, pub run_id: String,
        pub scheduled_at: i64, pub finished_at: Option<i64>, pub error_code: Option<String>,
    }
}

impl AutomationFailure {
    /// Where the run stopped and why, as the web words it: "Host · The host was offline.".
    #[must_use]
    pub fn reason(&self) -> String {
        match describe_run_failure(self.error_code.as_deref(), &AutomationRunStatus::Failed) {
            (Some(stage), reason) => format!("{stage} \u{00B7} {reason}"),
            (None, reason) => reason.to_owned(),
        }
    }

    /// When the row sorts: the end, else the due time.
    #[must_use]
    pub fn at(&self) -> i64 {
        self.finished_at.unwrap_or(self.scheduled_at)
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct AutomationFailurePage => "One page of automation failures." {
        pub failures: Vec<AutomationFailure>, pub next_cursor: Option<String>,
    }
}

/// An item kind's label (`suggestionKindLabel`).
#[must_use]
pub fn inbox_item_kind_label(kind: &str) -> &'static str {
    match kind {
        "followup" => "Suggested follow-up",
        "reminder" => "Reminder",
        _ => "For your information",
    }
}

/// The body's first non-empty line without its leading Markdown markers (`#`, `>`, `*`, `-` or `1.`), cut to 200 characters with an ellipsis (`suggestionPreview`).
#[must_use]
pub fn inbox_item_preview(body_md: &str) -> String {
    let Some(line) = body_md
        .split('\n')
        .map(strip_markers)
        .find(|line| !line.is_empty())
    else {
        return String::new();
    };
    if line.chars().count() > PREVIEW_CHARS {
        let mut cut: String = line.chars().take(PREVIEW_CHARS - 1).collect();
        cut.push('\u{2026}');
        cut
    } else {
        line.to_owned()
    }
}

fn strip_markers(line: &str) -> &str {
    let rest = line.trim_start();
    let digits = rest.chars().take_while(char::is_ascii_digit).count();
    // The digits are ASCII, so their count is also their length in bytes.
    let rest = rest
        .get(digits..)
        .filter(|_| digits > 0)
        .and_then(|after| after.strip_prefix('.'))
        .unwrap_or_else(|| rest.trim_start_matches(['#', '>', '*', '-']));
    rest.trim()
}

/// A plain web link: an http(s) URL with a host and no user name or password (`safeWebHref`).
#[must_use]
pub fn safe_web_link(reference: &str) -> Option<String> {
    let trimmed = reference.trim();
    let lower = trimmed.get(..8).unwrap_or(trimmed).to_ascii_lowercase();
    if !(lower.starts_with("http://") || lower.starts_with("https://")) {
        return None;
    }
    let url = Url::parse(trimmed).ok()?;
    let plain = matches!(url.scheme(), "http" | "https")
        && url.host_str().is_some_and(|host| !host.is_empty())
        && url.username().is_empty()
        && url.password().is_none();
    plain.then(|| url.to_string())
}

fn link_from(value: &Value) -> Result<InboxLink, String> {
    let obj = Obj::of(value, "link")?;
    let kind = obj.req_str("type")?;
    let reference = obj.req_str("ref")?;
    let trimmed = reference.trim();
    let target = if trimmed.is_empty() {
        None
    } else if kind == "session" {
        Some(InboxLinkTarget::Session(trimmed.to_owned()))
    } else {
        safe_web_link(trimmed).map(InboxLinkTarget::Web)
    };
    Ok(InboxLink {
        target,
        label: obj.str("label")?,
        reference,
    })
}

fn unique_links(links: Vec<InboxLink>) -> Vec<InboxLink> {
    let mut seen = BTreeSet::new();
    links
        .into_iter()
        .filter(|link| {
            link.target
                .as_ref()
                .is_some_and(|target| seen.insert(target.clone()))
        })
        .collect()
}

fn non_empty(object: &Map<String, Value>, key: &str) -> Option<String> {
    object
        .get(key)
        .and_then(Value::as_str)
        .filter(|text| !text.trim().is_empty())
        .map(str::to_owned)
}

fn chart_from(raw: &Value) -> Option<InboxChart> {
    let raw = raw.as_object()?;
    if raw.get("version").and_then(Value::as_u64) != Some(1) {
        return None;
    }
    let is_bar = match raw.get("type").and_then(Value::as_str)? {
        "bar" => true,
        "line" => false,
        _ => return None,
    };
    let title = non_empty(raw, "title")?;
    let labels: Vec<String> = raw
        .get("x")?
        .as_array()?
        .iter()
        .map(|label| label.as_str().map(str::to_owned))
        .collect::<Option<_>>()?;
    if labels.is_empty() || labels.len() > MAX_CHART_LABELS {
        return None;
    }
    let has = |label: &str| labels.iter().any(|known| known == label);
    let series = chart_series(raw, labels.len())?;
    let highlight = match raw.get("highlight") {
        None | Some(Value::Null) => None,
        Some(band) => {
            let from = band.get("from")?.as_str()?;
            let to = band.get("to")?.as_str()?;
            if !has(from) || !has(to) {
                return None;
            }
            Some((from.to_owned(), to.to_owned()))
        }
    };
    let markers = chart_markers(raw, &labels)?;
    let source = match raw.get("source") {
        None | Some(Value::Null) => None,
        Some(source) => {
            let source = source.as_object()?;
            let label = non_empty(source, "label")?;
            let href = source
                .get("href")
                .and_then(Value::as_str)
                .and_then(safe_web_link);
            Some((label, href))
        }
    };
    let unit = match raw.get("unit") {
        None | Some(Value::Null) => None,
        Some(Value::String(unit)) => (!unit.is_empty()).then(|| unit.clone()),
        Some(_) => return None,
    };
    Some(InboxChart {
        is_bar,
        title,
        unit,
        labels,
        series,
        highlight,
        markers,
        source,
    })
}

fn chart_series(raw: &Map<String, Value>, label_count: usize) -> Option<Vec<InboxChartSeries>> {
    let series_values = raw.get("series")?.as_array()?;
    if series_values.is_empty() || series_values.len() > MAX_CHART_SERIES {
        return None;
    }
    let series = series_values
        .iter()
        .map(|entry| {
            let entry = entry.as_object()?;
            let values: Vec<Option<f64>> = entry
                .get("values")?
                .as_array()?
                .iter()
                .map(|value| match value {
                    Value::Null => Some(None),
                    other => other.as_f64().filter(|v| v.is_finite()).map(Some),
                })
                .collect::<Option<_>>()?;
            (values.len() == label_count).then(|| InboxChartSeries {
                name: non_empty(entry, "name").unwrap_or_default(),
                values,
                emphasis: entry.get("emphasis").and_then(Value::as_bool) == Some(true),
            })
        })
        .collect::<Option<Vec<_>>>()?;
    series
        .iter()
        .all(|entry| !entry.name.is_empty())
        .then_some(series)
}

fn chart_markers(raw: &Map<String, Value>, labels: &[String]) -> Option<Vec<(String, String)>> {
    let marker_values = match raw.get("markers") {
        None | Some(Value::Null) => return Some(Vec::new()),
        Some(markers) => markers.as_array()?,
    };
    if marker_values.len() > MAX_CHART_MARKERS {
        return None;
    }
    marker_values
        .iter()
        .map(|marker| {
            let marker = marker.as_object()?;
            let at = marker.get("x")?.as_str()?;
            let label = non_empty(marker, "label")?;
            labels
                .iter()
                .any(|known| known == at)
                .then(|| (at.to_owned(), label))
        })
        .collect()
}

fn item_from(value: &Value) -> Result<AgentInboxItem, String> {
    let obj = Obj::of(value, "item")?;
    let actions = obj
        .opt_arr("actions")?
        .into_iter()
        .flatten()
        .filter_map(|action| {
            Some(InboxAction {
                label: action.get("label")?.as_str()?.to_owned(),
                prompt: action.get("prompt")?.as_str()?.to_owned(),
            })
        })
        .collect();
    let charts = obj
        .opt_arr("media")?
        .into_iter()
        .flatten()
        .filter(|block| block.get("type").and_then(Value::as_str) == Some("chart"))
        .filter_map(|block| block.get("chart").and_then(chart_from))
        .collect();
    decode_obj! { obj => AgentInboxItem {
        id: req_str, source_session_id: req_str, agent_id: str_or, kind: req_str, title: req_str,
        body_md: req_str, links = unique_links(obj.list("links", link_from)?),
        = actions, = charts, status: req_str, created_at: req_i64,
    }}
}

fn counts(obj: Obj<'_>) -> Result<(u64, bool), String> {
    Ok((obj.u64("unread_count")?, obj.bool("unread_count_capped")?))
}

impl AgentInboxPage {
    /// Decodes `GET /v1/inbox/items`.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let obj = Obj::of(value, ITEMS_PATH)?;
        let (unread_count, unread_count_capped) = counts(obj)?;
        decode_obj! { obj => Self {
            items: req_list("data", item_from), next_cursor: non_empty,
            = unread_count, = unread_count_capped,
        }}
    }
}

impl AgentInboxUpdate {
    /// Decodes a `PATCH /v1/inbox/items/{id}` answer: the item's fields with the counts.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let (unread_count, unread_count_capped) = counts(Obj::of(value, ITEMS_PATH)?)?;
        Ok(Self {
            item: item_from(value)?,
            unread_count,
            unread_count_capped,
        })
    }
}

impl AutomationFailurePage {
    /// Decodes `GET /v1/scheduled-tasks/inbox`.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let obj = Obj::of(value, AUTOMATION_INBOX_PATH)?;
        let failures = obj.req_list("data", |row| {
            let row = Obj::of(row, "failure")?;
            let time = |key: &str| row.get(key).and_then(Value::as_i64);
            decode_obj! { row => AutomationFailure {
                task_id: req_str, task_name: req_str, run_id: req_str,
                scheduled_at = time("scheduled_at").ok_or("`scheduled_at` is missing")?,
                finished_at = time("finished_at"), error_code: str,
            }}
        })?;
        Ok(Self {
            failures,
            next_cursor: obj.non_empty("next_cursor")?,
        })
    }
}

fn validate_item_id(item_id: &str) -> Result<(), SessionError> {
    if item_id.len() == 32 && item_id.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        Ok(())
    } else {
        Err(invalid_identifier(item_id))
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// A page of the caller's open items (`GET /v1/inbox/items`, unread and read).
    pub async fn agent_inbox_items(
        &self,
        after: Option<&str>,
    ) -> Result<AgentInboxPage, SessionError> {
        let mut query = cursor_query(INBOX_PAGE_SIZE, after);
        query.extend(OPEN_STATUSES.iter().map(|s| ("status", (*s).to_owned())));
        self.get_decoded(ITEMS_PATH, &query, AgentInboxPage::from_value)
            .await
    }

    /// Marks one bounded batch for the account whose Inbox initiated the action.
    pub async fn mark_inbox_read_batch(
        &self,
        account_id: &str,
        agent_id: Option<&str>,
        after: Option<&str>,
    ) -> Result<InboxReadBatch, SessionError> {
        const PATH: &str = "/v1/inbox/items/mark-read";
        if let Some(id) = agent_id {
            validate_item_id(id)?;
            if id.bytes().any(|byte| byte.is_ascii_uppercase()) {
                return Err(invalid_identifier(id));
            }
        }
        let body = json_map!(; "agent_id" => agent_id, "after" => after);
        let request = self.prepare("POST", PATH, &[], Some(&body))?;
        {
            let state = super::lock(&self.state);
            if state.scope_id().as_deref() != Some(account_id) || state.epoch != request.epoch {
                return Err(SessionError::NotConnected);
            }
        }
        let response = dispatch!(self, self.write(request).await)?;
        let value = super::requests::acknowledgement(PATH, &response)?;
        let uncertain = uncertain_ack(PATH);
        if value.get("next_cursor").is_none() {
            return Err(uncertain("missing next_cursor".into()));
        }
        let batch: InboxReadBatch =
            serde_json::from_value(value).map_err(|error| uncertain(error.to_string()))?;
        if batch
            .next_cursor
            .as_deref()
            .is_some_and(|cursor| cursor.is_empty() || Some(cursor) == after)
        {
            return Err(uncertain("invalid continuation cursor".into()));
        }
        Ok(batch)
    }

    /// Marks an open item read or unread (`PATCH /v1/inbox/items/{id}` with `status`).
    pub async fn mark_agent_inbox_item(
        &self,
        item_id: &str,
        read: bool,
    ) -> Result<AgentInboxUpdate, SessionError> {
        let body = json!({ "status": if read { "read" } else { "unread" } });
        self.patch_inbox_item(item_id, &body).await
    }

    /// Resolves an item: an action taken, or dismissed for a reason (`PATCH` with `resolution`).
    pub async fn resolve_agent_inbox_item(
        &self,
        item_id: &str,
        resolution: InboxResolution,
    ) -> Result<AgentInboxUpdate, SessionError> {
        let body = match resolution {
            InboxResolution::ActionTaken(index) => {
                json!({ "resolution": resolution.wire(), "resolution_action": index })
            }
            _ => json!({ "resolution": resolution.wire() }),
        };
        self.patch_inbox_item(item_id, &body).await
    }

    async fn patch_inbox_item(
        &self,
        item_id: &str,
        body: &Value,
    ) -> Result<AgentInboxUpdate, SessionError> {
        validate_item_id(item_id)?;
        self.write_acked(
            "PATCH",
            &format!("{ITEMS_PATH}/{item_id}"),
            body,
            AgentInboxUpdate::from_value,
        )
        .await
    }

    /// A page of the latest failed runs of automations that made no session (`GET /v1/scheduled-tasks/inbox`).
    pub async fn automation_failures(
        &self,
        after: Option<&str>,
    ) -> Result<AutomationFailurePage, SessionError> {
        self.get_decoded(
            AUTOMATION_INBOX_PATH,
            &cursor_query(INBOX_PAGE_SIZE, after),
            AutomationFailurePage::from_value,
        )
        .await
    }
}

#[cfg(test)]
#[path = "inbox_items_tests.rs"]
mod tests;
