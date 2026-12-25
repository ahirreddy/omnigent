//! The Inbox's server-side feeds beside the sessions.

use std::collections::BTreeSet;

use serde_json::{Map, Value, json};
use url::Url;

use super::SessionError;
use super::automations::{AutomationRunStatus, describe_run_failure};
use super::json::Obj;
use super::requests::{cursor_query, invalid_identifier, uncertain_ack};

const ITEMS_PATH: &str = "/v1/inbox/items";
const AUTOMATION_INBOX_PATH: &str = "/v1/scheduled-tasks/inbox";
pub const INBOX_PAGE_SIZE: u32 = 50;
const OPEN_STATUSES: [&str; 2] = ["unread", "read"];
const PREVIEW_CHARS: usize = 200;
const MAX_CHART_SERIES: usize = 4;
const MAX_CHART_LABELS: usize = 60;
const MAX_CHART_MARKERS: usize = 3;

client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)] pub enum InboxLinkTarget { Session(String), Web(String) }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum InboxResolution {
        ActionTaken(u32), AlreadyDone, Useful, NotRelevant, Incorrect, NotNow,
    }
}
client_records! {
    [Clone, PartialEq, Eq] pub struct InboxLink { target: Option<InboxLinkTarget>, label: Option<String>, reference: String }
    uniffi("InboxActionRecord") pub struct InboxAction { label: String, prompt: String }
    [Clone, PartialEq] pub struct InboxChart {
        is_bar: bool, title: String, unit: Option<String>, labels: Vec<String>,
        series: Vec<InboxChartSeries>, highlight: Option<(String, String)>,
        markers: Vec<(String, String)>, source: Option<(String, Option<String>)>,
    }
    [Clone, PartialEq] uniffi("InboxChartSeriesRecord") pub struct InboxChartSeries {
        name: String, values: Vec<Option<f64>>, emphasis: bool,
    }
    [Clone, PartialEq] pub struct AgentInboxItem {
        id: String, source_session_id: String, agent_id: String, kind: String, title: String,
        body_md: String, links: Vec<InboxLink>, actions: Vec<InboxAction>, charts: Vec<InboxChart>,
        status: String, created_at: i64,
    }
    [Clone, PartialEq] pub struct AgentInboxPage {
        items: Vec<AgentInboxItem>, next_cursor: Option<String>, unread_count: u64, unread_count_capped: bool,
    }
    [Clone, PartialEq, Eq, serde::Deserialize] uniffi("InboxReadBatchRecord") pub struct InboxReadBatch {
        marked_ids: Vec<String>, next_cursor: Option<String>, unread_count: u64, #[serde(default)] unread_count_capped: bool,
    }
    [Clone, PartialEq] pub struct AgentInboxUpdate { item: AgentInboxItem, unread_count: u64, unread_count_capped: bool }
    [Clone, PartialEq, Eq] pub struct AutomationFailure {
        task_id: String, task_name: String, run_id: String, scheduled_at: i64, finished_at: Option<i64>, error_code: Option<String>,
    }
    [Clone, PartialEq, Eq] pub struct AutomationFailurePage { failures: Vec<AutomationFailure>, next_cursor: Option<String> }
}
impl InboxResolution {
    pub const DISMISS_REASONS: [Self; 5] = [
        Self::AlreadyDone,
        Self::Useful,
        Self::NotRelevant,
        Self::Incorrect,
        Self::NotNow,
    ];
}
impl_fns! {
    InboxLink {
        #[must_use] pub fn title(&self) -> String => match (&self.label, &self.target) {
            (Some(label), _) => label.clone(),
            (None, Some(InboxLinkTarget::Session(_))) => "Open session".to_owned(),
            (None, _) => self.reference.clone(),
        };
    }
    AgentInboxItem {
        #[must_use] pub fn is_unread(&self) -> bool => self.status == "unread";
        #[must_use] pub fn is_open(&self) -> bool => OPEN_STATUSES.contains(&self.status.as_str());
    }
    InboxResolution {
        const fn meta(self) -> (&'static str, &'static str) => match self {
            Self::ActionTaken(_) => ("action_taken", "Action taken"),
            Self::AlreadyDone => ("already_done", "Already done"),
            Self::Useful => ("useful", "Useful, no action needed"),
            Self::NotRelevant => ("not_relevant", "Not relevant"),
            Self::Incorrect => ("incorrect", "Incorrect"),
            Self::NotNow => ("not_now", "Not now"),
        };
        #[must_use] pub const fn wire(self) -> &'static str => self.meta().0;
        #[must_use] pub const fn label(self) -> &'static str => self.meta().1;
    }
    AutomationFailure {
        #[must_use] pub fn reason(&self) -> String => match describe_run_failure(self.error_code.as_deref(), &AutomationRunStatus::Failed) {
            (Some(stage), reason) => format!("{stage} \u{00B7} {reason}"),
            (None, reason) => reason.to_owned(),
        };
        #[must_use] pub fn at(&self) -> i64 => self.finished_at.unwrap_or(self.scheduled_at);
    }
    AgentInboxPage {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, ITEMS_PATH)?;
            let (unread_count, unread_count_capped) = counts(obj)?;
            decode_obj! { obj => Self { items: req_list("data", item_from), next_cursor: non_empty, = unread_count, = unread_count_capped } }
        };
    }
    AgentInboxUpdate {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let (unread_count, unread_count_capped) = counts(Obj::of(value, ITEMS_PATH)?)?;
            Ok(Self { item: item_from(value)?, unread_count, unread_count_capped })
        };
    }
    AutomationFailurePage {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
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
            Ok(Self { failures, next_cursor: obj.non_empty("next_cursor")? })
        };
    }
}
fns! {
    #[must_use] pub fn inbox_item_kind_label(kind: &str) -> &'static str => match kind {
        "followup" => "Suggested follow-up", "reminder" => "Reminder", _ => "For your information",
    };
    #[must_use] pub fn inbox_item_preview(body_md: &str) -> String => {
        let Some(line) = body_md.split('\n').map(strip_markers).find(|l| !l.is_empty()) else { return String::new(); };
        if line.chars().count() > PREVIEW_CHARS {
            let mut cut: String = line.chars().take(PREVIEW_CHARS - 1).collect();
            cut.push('\u{2026}');
            cut
        } else { line.to_owned() }
    };
    fn strip_markers(line: &str) -> &str => {
        let rest = line.trim_start();
        let digits = rest.chars().take_while(char::is_ascii_digit).count();
        rest.get(digits..).filter(|_| digits > 0).and_then(|after| after.strip_prefix('.'))
            .unwrap_or_else(|| rest.trim_start_matches(['#', '>', '*', '-'])).trim()
    };
    #[must_use] pub fn safe_web_link(reference: &str) -> Option<String> => {
        let trimmed = reference.trim();
        let lower = trimmed.get(..8).unwrap_or(trimmed).to_ascii_lowercase();
        if !(lower.starts_with("http://") || lower.starts_with("https://")) { return None; }
        let url = Url::parse(trimmed).ok()?;
        let plain = matches!(url.scheme(), "http" | "https") && url.host_str().is_some_and(|h| !h.is_empty())
            && url.username().is_empty() && url.password().is_none();
        plain.then(|| url.to_string())
    };
    fn link_from(value: &Value) -> Result<InboxLink, String> => {
        let obj = Obj::of(value, "link")?;
        let (kind, reference) = (obj.req_str("type")?, obj.req_str("ref")?);
        let trimmed = reference.trim();
        let target = if trimmed.is_empty() { None }
            else if kind == "session" { Some(InboxLinkTarget::Session(trimmed.to_owned())) }
            else { safe_web_link(trimmed).map(InboxLinkTarget::Web) };
        Ok(InboxLink { target, label: obj.str("label")?, reference })
    };
    fn unique_links(links: Vec<InboxLink>) -> Vec<InboxLink> => {
        let mut seen = BTreeSet::new();
        links.into_iter().filter(|l| l.target.as_ref().is_some_and(|t| seen.insert(t.clone()))).collect()
    };
    fn non_empty(object: &Map<String, Value>, key: &str) -> Option<String> =>
        object.get(key).and_then(Value::as_str).filter(|t| !t.trim().is_empty()).map(str::to_owned);
    fn chart_from(raw: &Value) -> Option<InboxChart> => {
        let raw = raw.as_object()?;
        if raw.get("version").and_then(Value::as_u64) != Some(1) { return None; }
        let is_bar = match raw.get("type").and_then(Value::as_str)? { "bar" => true, "line" => false, _ => return None };
        let title = non_empty(raw, "title")?;
        let labels: Vec<String> = raw.get("x")?.as_array()?.iter().map(|l| l.as_str().map(str::to_owned)).collect::<Option<_>>()?;
        if labels.is_empty() || labels.len() > MAX_CHART_LABELS { return None; }
        let has = |label: &str| labels.iter().any(|k| k == label);
        let series = chart_series(raw, labels.len())?;
        let highlight = match raw.get("highlight") {
            None | Some(Value::Null) => None,
            Some(b) => {
                let (from, to) = (b.get("from")?.as_str()?, b.get("to")?.as_str()?);
                (has(from) && has(to)).then(|| (from.to_owned(), to.to_owned()))?
                    .into()
            }
        };
        let markers = chart_markers(raw, &labels)?;
        let source = match raw.get("source") {
            None | Some(Value::Null) => None,
            Some(s) => {
                let s = s.as_object()?;
                Some((non_empty(s, "label")?, s.get("href").and_then(Value::as_str).and_then(safe_web_link)))
            }
        };
        let unit = match raw.get("unit") {
            None | Some(Value::Null) => None,
            Some(Value::String(u)) => (!u.is_empty()).then(|| u.clone()),
            Some(_) => return None,
        };
        Some(InboxChart { is_bar, title, unit, labels, series, highlight, markers, source })
    };
    fn chart_series(raw: &Map<String, Value>, label_count: usize) -> Option<Vec<InboxChartSeries>> => {
        let series_values = raw.get("series")?.as_array()?;
        if series_values.is_empty() || series_values.len() > MAX_CHART_SERIES { return None; }
        let series = series_values.iter().map(|entry| {
            let entry = entry.as_object()?;
            let values: Vec<Option<f64>> = entry.get("values")?.as_array()?.iter().map(|v| match v {
                Value::Null => Some(None),
                other => other.as_f64().filter(|n| n.is_finite()).map(Some),
            }).collect::<Option<_>>()?;
            (values.len() == label_count).then(|| InboxChartSeries {
                name: non_empty(entry, "name").unwrap_or_default(), values,
                emphasis: entry.get("emphasis").and_then(Value::as_bool) == Some(true),
            })
        }).collect::<Option<Vec<_>>>()?;
        series.iter().all(|e| !e.name.is_empty()).then_some(series)
    };
    fn chart_markers(raw: &Map<String, Value>, labels: &[String]) -> Option<Vec<(String, String)>> => {
        let marker_values = match raw.get("markers") { None | Some(Value::Null) => return Some(Vec::new()), Some(m) => m.as_array()? };
        if marker_values.len() > MAX_CHART_MARKERS { return None; }
        marker_values.iter().map(|m| {
            let m = m.as_object()?;
            let (at, label) = (m.get("x")?.as_str()?, non_empty(m, "label")?);
            labels.iter().any(|k| k == at).then(|| (at.to_owned(), label))
        }).collect()
    };
    fn item_from(value: &Value) -> Result<AgentInboxItem, String> => {
        let obj = Obj::of(value, "item")?;
        let actions = obj.opt_arr("actions")?.into_iter().flatten().filter_map(|a| {
            Some(InboxAction { label: a.get("label")?.as_str()?.to_owned(), prompt: a.get("prompt")?.as_str()?.to_owned() })
        }).collect();
        let charts = obj.opt_arr("media")?.into_iter().flatten()
            .filter(|b| b.get("type").and_then(Value::as_str) == Some("chart"))
            .filter_map(|b| b.get("chart").and_then(chart_from)).collect();
        decode_obj! { obj => AgentInboxItem {
            id: req_str, source_session_id: req_str, agent_id: str_or, kind: req_str, title: req_str,
            body_md: req_str, links = unique_links(obj.list("links", link_from)?),
            = actions, = charts, status: req_str, created_at: req_i64,
        }}
    };
    fn counts(obj: Obj<'_>) -> Result<(u64, bool), String> => Ok((obj.u64("unread_count")?, obj.bool("unread_count_capped")?));
    fn validate_item_id(item_id: &str) -> Result<(), SessionError> =>
        if item_id.len() == 32 && item_id.bytes().all(|b| b.is_ascii_hexdigit()) { Ok(()) } else { Err(invalid_identifier(item_id)) };
}
client_methods! {
    pub async fn agent_inbox_items(&self, after: Option<&str>) -> AgentInboxPage => {
        let mut query = cursor_query(INBOX_PAGE_SIZE, after);
        query.extend(OPEN_STATUSES.iter().map(|s| ("status", (*s).to_owned())));
        self.get_decoded(ITEMS_PATH, &query, AgentInboxPage::from_value).await
    };
    pub async fn mark_inbox_read_batch(&self, account_id: &str, agent_id: Option<&str>, after: Option<&str>) -> InboxReadBatch => {
        const PATH: &str = "/v1/inbox/items/mark-read";
        if let Some(id) = agent_id {
            validate_item_id(id)?;
            if id.bytes().any(|b| b.is_ascii_uppercase()) { return Err(invalid_identifier(id)); }
        }
        let body = json_map!(; "agent_id" => agent_id, "after" => after);
        let request = self.prepare("POST", PATH, &[], Some(&body))?;
        {
            let state = super::lock(&self.state);
            if state.scope_id().as_deref() != Some(account_id) || state.epoch != request.epoch { return Err(SessionError::NotConnected); }
        }
        let response = dispatch!(self, self.write(request).await)?;
        let value = super::requests::acknowledgement(PATH, &response)?;
        let uncertain = uncertain_ack(PATH);
        if value.get("next_cursor").is_none() { return Err(uncertain("missing next_cursor".into())); }
        let batch: InboxReadBatch = serde_json::from_value(value).map_err(|e| uncertain(e.to_string()))?;
        if batch.next_cursor.as_deref().is_some_and(|c| c.is_empty() || Some(c) == after) {
            return Err(uncertain("invalid continuation cursor".into()));
        }
        Ok(batch)
    };
    pub async fn mark_agent_inbox_item(&self, item_id: &str, read: bool) -> AgentInboxUpdate =>
        self.patch_inbox_item(item_id, &json!({ "status": if read { "read" } else { "unread" } })).await;
    pub async fn resolve_agent_inbox_item(&self, item_id: &str, resolution: InboxResolution) -> AgentInboxUpdate => {
        let body = match resolution {
            InboxResolution::ActionTaken(index) => json!({ "resolution": resolution.wire(), "resolution_action": index }),
            _ => json!({ "resolution": resolution.wire() }),
        };
        self.patch_inbox_item(item_id, &body).await
    };
    async fn patch_inbox_item(&self, item_id: &str, body: &Value) -> AgentInboxUpdate => {
        validate_item_id(item_id)?;
        self.write_acked("PATCH", &format!("{ITEMS_PATH}/{item_id}"), body, AgentInboxUpdate::from_value).await
    };
    pub get automation_failures(&self, after: Option<&str>) -> AutomationFailurePage =>
        (AUTOMATION_INBOX_PATH, &cursor_query(INBOX_PAGE_SIZE, after), AutomationFailurePage::from_value);
}

#[cfg(test)]
#[path = "inbox_items_tests.rs"]
mod tests;
