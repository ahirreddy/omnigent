//! A session's journal and the tasks it shows: the plan its agent follows and each step's statuses, as the web's Tasks tab reads them.

pub mod messages;
pub mod tasks;
pub mod view;

use serde_json::{Map, Value};

use crate::client::json::{as_object, opt_array, opt_bool, opt_str, req_str};
use crate::macros::{enum_table, pub_enums, pub_structs};

/// What a task waiting for the user says.
pub const WAITING_FOR_YOU: &str = "Waiting for you";

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub enum JournalEntryKind { Status, Note, Dispatch, DispatchResult, Plan, PlanStatus, Unknown(String) }
}

impl JournalEntryKind {
    /// The kind named `kind`, keeping one newer than this client.
    #[must_use]
    pub fn of(kind: &str) -> Self {
        match kind {
            "status" => Self::Status,
            "note" => Self::Note,
            "dispatch" => Self::Dispatch,
            "dispatch_result" => Self::DispatchResult,
            "plan" => Self::Plan,
            "plan_status" => Self::PlanStatus,
            other => Self::Unknown(other.to_owned()),
        }
    }

    /// The wire name of this kind.
    #[must_use]
    pub fn as_str(&self) -> &str {
        match self {
            Self::Status => "status",
            Self::Note => "note",
            Self::Dispatch => "dispatch",
            Self::DispatchResult => "dispatch_result",
            Self::Plan => "plan",
            Self::PlanStatus => "plan_status",
            Self::Unknown(other) => other,
        }
    }
}

#[cfg(feature = "uniffi")]
uniffi::custom_type!(JournalEntryKind, String, {
    lower: |kind| kind.as_str().to_owned(),
    try_lift: |value| Ok(JournalEntryKind::of(value.as_str())),
});

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum StepStatus { Started, Done, NeedsInput, Failed }
}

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

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum GraphRevision {
        Text(#[cfg_attr(feature = "uniffi", uniffi(name = "value"))] String),
        Number(#[cfg_attr(feature = "uniffi", uniffi(name = "value"))] i64),
    }
}

impl GraphRevision {
    fn of(value: &Value) -> Option<Self> {
        match value {
            Value::String(text) => Some(Self::Text(text.clone())),
            Value::Number(number) => number.as_i64().map(Self::Number),
            _ => None,
        }
    }
}

pub(crate) fn plan_steps(content: &Map<String, Value>) -> Vec<PlanStep> {
    let Some(Value::Array(steps)) = content.get("steps") else {
        return vec![];
    };
    steps
        .iter()
        .filter_map(Value::as_object)
        .filter_map(|step| {
            let id = step.get("id")?.as_str()?.to_owned();
            let name = step
                .get("name")
                .and_then(Value::as_str)
                .map_or_else(|| id.clone(), str::to_owned);
            let depends_on = step
                .get("depends_on")
                .and_then(Value::as_array)
                .map(|ids| {
                    ids.iter()
                        .filter_map(Value::as_str)
                        .map(str::to_owned)
                        .collect()
                })
                .unwrap_or_default();
            Some(PlanStep {
                id,
                name,
                goal: step.get("goal").and_then(Value::as_str).map(str::to_owned),
                depends_on,
            })
        })
        .collect()
}

impl JournalEntry {
    /// Decodes one entry of `GET /v1/sessions/{id}/journal` or `session.journal.appended`.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, "journal entry")?;
        let integer = |key: &str| -> Result<i64, String> {
            object
                .get(key)
                .and_then(Value::as_i64)
                .ok_or_else(|| format!("`{key}` is not an integer"))
        };
        let empty = Map::new();
        let content = match object.get("content") {
            Some(Value::Object(content)) => content,
            None | Some(Value::Null) => &empty,
            Some(_) => return Err("`content` is not an object".to_owned()),
        };
        let string = |key: &str| content.get(key).and_then(Value::as_str).map(str::to_owned);
        Ok(Self {
            id: req_str(object, "id")?,
            position: integer("position")?,
            created_at: integer("created_at")?,
            scheduled_task_run_id: opt_str(object, "scheduled_task_run_id")?,
            step: opt_str(object, "step")?,
            kind: JournalEntryKind::of(&req_str(object, "kind")?),
            workflow_id: opt_str(object, "workflow_id")?,
            status: content
                .get("status")
                .and_then(Value::as_str)
                .and_then(StepStatus::parse),
            text: string("text"),
            name: string("name"),
            steps: plan_steps(content),
            version: content.get("version").and_then(Value::as_i64),
            graph_revision: content.get("graph_revision").and_then(GraphRevision::of),
            description: string("description"),
        })
    }

    /// The workflow description a planning chat proposed with this plan, when it is not blank (`planDescription`).
    #[must_use]
    pub fn plan_description(&self) -> Option<&str> {
        self.description
            .as_deref()
            .filter(|description| !description.trim().is_empty())
    }

    /// A plan's name, when it has a non-blank one (`planName`).
    #[must_use]
    pub fn plan_name(&self) -> Option<&str> {
        self.name.as_deref().filter(|name| !name.trim().is_empty())
    }
}

impl JournalPage {
    /// Decodes a `GET /v1/sessions/{id}/journal` body.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, "journal page")?;
        let data = opt_array(object, "data")?
            .map(|entries| {
                entries
                    .iter()
                    .map(JournalEntry::from_value)
                    .collect::<Result<Vec<_>, _>>()
            })
            .transpose()?
            .unwrap_or_default();
        Ok(Self {
            data,
            last_id: opt_str(object, "last_id")?,
            has_more: opt_bool(object, "has_more")?.unwrap_or(false),
        })
    }
}

/// Entries in position order without repeats; a later copy of an entry wins (`mergeJournalEntries`).
#[must_use]
pub fn merge_journal_entries(lists: &[&[JournalEntry]]) -> Vec<JournalEntry> {
    let mut merged: Vec<JournalEntry> = Vec::new();
    for entry in lists.iter().flat_map(|list| list.iter()) {
        match merged.iter_mut().find(|known| known.id == entry.id) {
            Some(known) => known.clone_from(entry),
            None => merged.push(entry.clone()),
        }
    }
    merged.sort_by_key(|entry| entry.position);
    merged
}

/// The newest plan among `entries`, which are in position order (`currentPlan`).
#[must_use]
pub fn current_plan(entries: &[JournalEntry]) -> Option<&JournalEntry> {
    entries
        .iter()
        .rev()
        .find(|entry| entry.kind == JournalEntryKind::Plan)
}

/// The current graph's revision, kept across plans that change only its names (`planGraphRevision`).
#[must_use]
pub fn plan_graph_revision(entries: &[JournalEntry]) -> Option<GraphRevision> {
    let plan_index = entries
        .iter()
        .rposition(|entry| entry.kind == JournalEntryKind::Plan)?;
    let plan = entries.get(plan_index)?;
    if let Some(recorded) = &plan.graph_revision {
        return Some(recorded.clone());
    }
    let graph = |entry: &JournalEntry| {
        let mut steps: Vec<(String, Vec<String>)> = entry
            .steps
            .iter()
            .map(|step| {
                let mut depends_on = step.depends_on.clone();
                depends_on.sort();
                (step.id.clone(), depends_on)
            })
            .collect();
        steps.sort_by(|left, right| left.0.cmp(&right.0));
        steps
    };
    let key = graph(plan);
    let mut position = plan.position;
    let mut previous = plan.position;
    for entry in entries.iter().take(plan_index).rev() {
        if entry.position != previous - 1 {
            break;
        }
        previous = entry.position;
        if entry.kind == JournalEntryKind::PlanStatus {
            break;
        }
        if entry.kind != JournalEntryKind::Plan {
            continue;
        }
        if graph(entry) != key {
            break;
        }
        position = entry.position;
    }
    Some(GraphRevision::Number(position))
}

/// The saved workflow the current plan came from (`planWorkflowId`): the plan that started the run names it, and a later plan keeping one of its steps came from it too.
#[must_use]
pub fn plan_workflow_id(entries: &[JournalEntry]) -> Option<String> {
    let boundary = entries
        .iter()
        .rposition(|entry| entry.kind == JournalEntryKind::PlanStatus)
        .map_or(0, |index| index + 1);
    let invocation = entries.get(boundary..).unwrap_or_default();
    let plan = current_plan(invocation)?;
    if let Some(workflow) = &plan.workflow_id {
        return Some(workflow.clone());
    }
    let start = invocation
        .iter()
        .rev()
        .find(|entry| entry.kind == JournalEntryKind::Plan && entry.workflow_id.is_some())?;
    let shared = plan
        .steps
        .iter()
        .any(|step| start.steps.iter().any(|origin| origin.id == step.id));
    shared.then(|| start.workflow_id.clone()).flatten()
}

#[cfg(test)]
mod tests;
