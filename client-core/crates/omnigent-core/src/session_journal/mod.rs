//! A session's journal and the tasks it shows.

pub mod messages;
pub mod tasks;
pub mod view;

use serde_json::{Map, Value};

use crate::client::json::{as_object, opt_array, opt_bool, opt_str, req_str};
use crate::macros::{build, enum_table, fmt, lut, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    pub const WAITING_FOR_YOU: &str = "Waiting for you" => "What a task waiting for the user says.";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub enum JournalEntryKind { Status, Note, Dispatch, DispatchResult, Plan, PlanStatus, Unknown(String) }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum StepStatus { Started, Done, NeedsInput, Failed }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum GraphRevision {
        Text(#[cfg_attr(feature = "uniffi", uniffi(name = "value"))] String),
        Number(#[cfg_attr(feature = "uniffi", uniffi(name = "value"))] i64),
    }
}

#[cfg(feature = "uniffi")]
uniffi::custom_type!(JournalEntryKind, String, {
    lower: |kind| kind.as_str().to_owned(),
    try_lift: |value| Ok(JournalEntryKind::of(value.as_str())),
});

enum_table! {
    impl StepStatus;
    /// The name the server writes.
    #[must_use] pub const fn as_str;
    /// How a step's history names it (`ENTRY_LABELS`).
    #[must_use] pub const fn label;
    /// The status named `value`, when it is one.
    #[must_use] pub fn parse;
    {
        Started => ("started", "Started"),
        Done => ("done", "Done"),
        NeedsInput => ("needs_input", WAITING_FOR_YOU),
        Failed => ("failed", "Failed"),
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PlanStep { pub id: String, pub name: String, pub goal: Option<String>, pub depends_on: Vec<String> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct JournalEntry {
        pub id: String, pub position: i64, pub created_at: i64, pub scheduled_task_run_id: Option<String>,
        pub step: Option<String>, pub kind: JournalEntryKind, pub workflow_id: Option<String>,
        pub status: Option<StepStatus>, pub text: Option<String>, pub name: Option<String>,
        pub steps: Vec<PlanStep>, pub version: Option<i64>, pub graph_revision: Option<GraphRevision>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub description: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct JournalPage { pub data: Vec<JournalEntry>, pub last_id: Option<String>, pub has_more: bool }
}

impl JournalEntryKind {
    methods! {
        #[must_use] pub fn of(kind: &str) -> Self => "The kind named `kind`, keeping unknown values." {
            lut! { kind;
                "status" => Self::Status; "note" => Self::Note; "dispatch" => Self::Dispatch;
                "dispatch_result" => Self::DispatchResult; "plan" => Self::Plan; "plan_status" => Self::PlanStatus;
                other => Self::Unknown(other.to_owned());
            }
        }
        #[must_use] pub fn as_str(&self) -> &str => "The wire name of this kind." {
            lut! { self;
                Self::Status => "status"; Self::Note => "note"; Self::Dispatch => "dispatch";
                Self::DispatchResult => "dispatch_result"; Self::Plan => "plan"; Self::PlanStatus => "plan_status";
                Self::Unknown(other) => other;
            }
        }
    }
}

impl GraphRevision {
    methods! {
        fn of(value: &Value) -> Option<Self> {
            lut! { value; Value::String(t) => Some(Self::Text(t.clone())); Value::Number(n) => n.as_i64().map(Self::Number); _ => None; }
        }
    }
}

impl JournalEntry {
    methods! {
        /// Decodes one journal entry.
        /// # Errors
        /// A description of the first field with the wrong shape.
        pub fn from_value(value: &Value) -> Result<Self, String> {
            let object = as_object(value, "journal entry")?;
            let integer = |k: &str| object.get(k).and_then(Value::as_i64).ok_or_else(|| fmt! { "`{k}` is not an integer" });
            let empty = Map::new();
            let content = lut! { object.get("content");
                Some(Value::Object(c)) => c; None | Some(Value::Null) => &empty;
                Some(_) => return Err("`content` is not an object".to_owned());
            };
            let s = |k: &str| content.get(k).and_then(Value::as_str).map(str::to_owned);
            Ok(build! { Self {
                id: req_str(object, "id")?, position: integer("position")?, created_at: integer("created_at")?,
                scheduled_task_run_id: opt_str(object, "scheduled_task_run_id")?, step: opt_str(object, "step")?,
                kind: JournalEntryKind::of(&req_str(object, "kind")?), workflow_id: opt_str(object, "workflow_id")?,
                status: content.get("status").and_then(Value::as_str).and_then(StepStatus::parse),
                text: s("text"), name: s("name"), steps: plan_steps(content),
                version: content.get("version").and_then(Value::as_i64),
                graph_revision: content.get("graph_revision").and_then(GraphRevision::of), description: s("description"),
            } })
        }
        #[must_use] pub fn plan_description(&self) -> Option<&str> => "Non-blank workflow description proposed with this plan." { self.description.as_deref().filter(|d| !d.trim().is_empty()) }
        #[must_use] pub fn plan_name(&self) -> Option<&str> => "Non-blank plan name." { self.name.as_deref().filter(|n| !n.trim().is_empty()) }
    }
}

impl JournalPage {
    methods! {
        /// Decodes a `GET /v1/sessions/{id}/journal` body.
        /// # Errors
        /// A description of the first field with the wrong shape.
        pub fn from_value(value: &Value) -> Result<Self, String> {
            let object = as_object(value, "journal page")?;
            let data = opt_array(object, "data")?.map(|e| e.iter().map(JournalEntry::from_value).collect::<Result<Vec<_>, _>>()).transpose()?.unwrap_or_default();
            Ok(build! { Self { data, last_id: opt_str(object, "last_id")?, has_more: opt_bool(object, "has_more")?.unwrap_or(false) } })
        }
    }
}

methods! {
    pub(crate) fn plan_steps(content: &Map<String, Value>) -> Vec<PlanStep> {
        let Some(Value::Array(steps)) = content.get("steps") else { return vec![]; };
        steps.iter().filter_map(Value::as_object).filter_map(|step| {
            let id = step.get("id")?.as_str()?.to_owned();
            let name = step.get("name").and_then(Value::as_str).map_or_else(|| id.clone(), str::to_owned);
            let depends_on = step.get("depends_on").and_then(Value::as_array)
                .map(|ids| ids.iter().filter_map(Value::as_str).map(str::to_owned).collect()).unwrap_or_default();
            Some(build! { PlanStep { id, name, goal: step.get("goal").and_then(Value::as_str).map(str::to_owned), depends_on } })
        }).collect()
    }
    #[must_use] pub fn merge_journal_entries(lists: &[&[JournalEntry]]) -> Vec<JournalEntry> => "Entries in position order without repeats; later copy wins." {
        let mut merged: Vec<JournalEntry> = Vec::new();
        for entry in lists.iter().flat_map(|list| list.iter()) {
            lut! { merged.iter_mut().find(|k| k.id == entry.id); Some(k) => k.clone_from(entry); None => merged.push(entry.clone()); }
        }
        merged.sort_by_key(|e| e.position);
        merged
    }
    #[must_use] pub fn current_plan(entries: &[JournalEntry]) -> Option<&JournalEntry> => "The newest plan among `entries`." {
        entries.iter().rev().find(|e| e.kind == JournalEntryKind::Plan)
    }
    #[must_use] pub fn plan_graph_revision(entries: &[JournalEntry]) -> Option<GraphRevision> => "Current graph revision, preserved across rename-only plan updates." {
        let plan_index = entries.iter().rposition(|e| e.kind == JournalEntryKind::Plan)?;
        let plan = entries.get(plan_index)?;
        if let Some(recorded) = &plan.graph_revision { return Some(recorded.clone()); }
        let graph = |entry: &JournalEntry| {
            let mut steps: Vec<_> = entry.steps.iter().map(|s| { let mut d = s.depends_on.clone(); d.sort(); (s.id.clone(), d) }).collect();
            steps.sort_by(|l, r| l.0.cmp(&r.0));
            steps
        };
        let (key, mut position, mut previous) = (graph(plan), plan.position, plan.position);
        for entry in entries.iter().take(plan_index).rev() {
            if entry.position != previous - 1 { break; }
            previous = entry.position;
            if entry.kind == JournalEntryKind::PlanStatus { break; }
            if entry.kind != JournalEntryKind::Plan { continue; }
            if graph(entry) != key { break; }
            position = entry.position;
        }
        Some(GraphRevision::Number(position))
    }
    #[must_use] pub fn plan_workflow_id(entries: &[JournalEntry]) -> Option<String> => "Saved workflow the current plan came from." {
        let boundary = entries.iter().rposition(|e| e.kind == JournalEntryKind::PlanStatus).map_or(0, |i| i + 1);
        let invocation = entries.get(boundary..).unwrap_or_default();
        let plan = current_plan(invocation)?;
        if let Some(wf) = &plan.workflow_id { return Some(wf.clone()); }
        let start = invocation.iter().rev().find(|e| e.kind == JournalEntryKind::Plan && e.workflow_id.is_some())?;
        plan.steps.iter().any(|s| start.steps.iter().any(|o| o.id == s.id)).then(|| start.workflow_id.clone()).flatten()
    }
}

#[cfg(test)]
mod tests;
