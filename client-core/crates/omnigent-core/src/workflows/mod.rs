//! Saved workflows: reusable plans an agent runs step by step and descendant runs shown in Chat's Tasks tab.

use serde_json::{Map, Value};

use crate::client::json::{as_object, opt_array, opt_bool, opt_object, opt_str, req_str};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs};
use crate::session_journal::{GraphRevision, JournalEntry, PlanStep, plan_steps};

pub mod graph;
pub mod runs;

pub_consts! {
    pub const WORKFLOW_SKILL: &str = "workflow" => "The framework skill that plans and runs a workflow (`/workflow <description>`).";
    pub const SAVE_WORKFLOW_SKILL: &str = "save-workflow" => "The framework skill that saves a session's plan as a reusable workflow.";
    pub const REVIEW_PLAN_FIRST: &str = "Let me review the plan before you start the work." => "Added when the user reviews the plan before work starts.";
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum RunSessionStatus { Idle, Running, Failed }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SavedWorkflow {
        pub id: String, pub name: String, pub description: String, pub is_draft: bool, pub shared_with_me: bool,
        pub owner_display_name: Option<String>, pub shareable: bool, pub created_at: i64, pub updated_at: i64,
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct RunProgress { pub total: u32, pub started: u32, pub done: u32, pub needs_input: u32, pub failed: u32 }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct RunStarter { pub session_id: String, pub title: String }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[allow(clippy::struct_excessive_bools, reason = "independent facts of the server's record, mirrored one to one")] #[allow(clippy::use_self, reason = "UniFFI names the nested runs' record type from the field as written")] pub struct WorkflowRun {
        pub id: String, pub workflow_id: String, pub plan_graph_revision: Option<GraphRevision>, pub session_id: String, pub title: String,
        pub started_at: i64, pub is_current: bool, pub session_status: RunSessionStatus, pub background_work_running: bool,
        pub sandbox_launching: bool, pub archived: bool, pub progress: RunProgress, pub steps: Vec<PlanStep>, pub statuses: Vec<JournalEntry>,
        pub workflow_name: Option<String>, pub started_by: Option<RunStarter>, pub descendant_runs: Vec<WorkflowRun>,
        pub descendant_run_count: u32, pub descendant_runs_cursor: Option<String>, pub descendant_runs_active: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct WorkflowPage { pub workflows: Vec<SavedWorkflow>, pub next_cursor: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct WorkflowRunPage { pub runs: Vec<WorkflowRun>, pub next_cursor: Option<String> }
}

impl SavedWorkflow {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes a workflow.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "workflow")?;
            Ok(build! { Self {
                id: req_str(o, "id")?, name: req_str(o, "name")?, description: opt_str(o, "description")?.unwrap_or_default(),
                is_draft: opt_bool(o, "is_draft")?.unwrap_or(false),
                shared_with_me: opt_str(o, "viewer_role")?.as_deref() == Some("viewer"),
                owner_display_name: opt_str(o, "owner_display_name")?.filter(|n| !n.trim().is_empty()),
                shareable: opt_bool(o, "shareable")?.unwrap_or(true),
                created_at: opt_i64(o, "created_at")?.unwrap_or(0), updated_at: opt_i64(o, "updated_at")?.unwrap_or(0),
            } })
        }
        #[must_use] pub fn shared_by(&self) -> Option<String> => "Who shared it, for \"Shared by …\": the owner's name, else \"someone else\"." {
            self.shared_with_me.then(|| self.owner_display_name.clone().unwrap_or_else(|| "someone else".to_owned()))
        }
    }
}

impl WorkflowPage {
    methods! {
        pub fn from_owned_value(value: &Value) -> Result<Self, String> => "Decodes a page of the caller's own workflows.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "workflow list")?;
            let has_more = opt_bool(o, "has_more")?.unwrap_or(false);
            let cursor = opt_str(o, "next_cursor")?.or(opt_str(o, "last_id")?);
            Ok(Self { workflows: opt_vec(o, "data", SavedWorkflow::from_value)?, next_cursor: choose! { has_more => cursor; None } })
        }
        pub fn from_shared_value(value: &Value) -> Result<Self, String> => "Decodes a page of the workflows shared with the caller.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "shared workflow list")?;
            let workflows = opt_vec(o, "data", SavedWorkflow::from_value)?.into_iter().map(|w| SavedWorkflow { shared_with_me: true, ..w }).collect();
            Ok(Self { workflows, next_cursor: opt_str(o, "next_cursor")? })
        }
    }
}

impl WorkflowRun {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes a run of `GET /v1/workflows/{id}/runs` or its descendant pages.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "workflow run")?;
            let progress = opt_object(o, "progress")?.map(|p| -> Result<RunProgress, String> {
                Ok(build! { RunProgress { total: count(p, "total")?, started: count(p, "started")?, done: count(p, "done")?, needs_input: count(p, "needs_input")?, failed: count(p, "failed")? } })
            }).transpose()?.unwrap_or_default();
            let session_status = lut! { opt_str(o, "session_status")?.as_deref(); Some("running") => RunSessionStatus::Running; Some("failed") => RunSessionStatus::Failed; _ => RunSessionStatus::Idle; };
            let started_by = opt_object(o, "started_by")?.map(|s| -> Result<RunStarter, String> {
                Ok(RunStarter { session_id: req_str(s, "session_id")?, title: opt_str(s, "title")?.unwrap_or_default() })
            }).transpose()?;
            Ok(build! { Self {
                id: req_str(o, "id")?, workflow_id: opt_str(o, "workflow_id")?.unwrap_or_default(),
                plan_graph_revision: graph_revision(o.get("plan_graph_revision")), session_id: req_str(o, "session_id")?,
                title: opt_str(o, "title")?.unwrap_or_default(), started_at: opt_i64(o, "started_at")?.unwrap_or(0),
                is_current: opt_bool(o, "is_current")?.unwrap_or(false), session_status,
                background_work_running: opt_bool(o, "background_work_running")?.unwrap_or(false),
                sandbox_launching: opt_bool(o, "sandbox_launching")?.unwrap_or(false),
                archived: opt_bool(o, "archived")?.unwrap_or(false), progress, steps: plan_steps(o),
                statuses: opt_vec(o, "statuses", JournalEntry::from_value)?, workflow_name: opt_str(o, "workflow_name")?,
                started_by, descendant_runs: opt_vec(o, "descendant_runs", Self::from_value)?,
                descendant_run_count: count(o, "descendant_run_count")?, descendant_runs_cursor: opt_str(o, "descendant_runs_cursor")?,
                descendant_runs_active: opt_bool(o, "descendant_runs_active")?.unwrap_or(false),
            } })
        }
    }
}

impl WorkflowRunPage {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes a page of runs.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "workflow run list")?;
            Ok(Self { runs: opt_vec(o, "data", WorkflowRun::from_value)?, next_cursor: opt_str(o, "next_cursor")? })
        }
    }
}

methods! {
    fn opt_i64(object: &Map<String, Value>, key: &str) -> Result<Option<i64>, String> {
        lut! { object.get(key); None | Some(Value::Null) => Ok(None); Some(v) => v.as_i64().map(Some).ok_or_else(|| format!("`{key}` is not an integer")); }
    }
    fn count(object: &Map<String, Value>, key: &str) -> Result<u32, String> { Ok(u32::try_from(opt_i64(object, key)?.unwrap_or(0).max(0)).unwrap_or(u32::MAX)) }
    fn opt_vec<T>(object: &Map<String, Value>, key: &str, parse: fn(&Value) -> Result<T, String>) -> Result<Vec<T>, String> {
        opt_array(object, key)?.map(|rows| rows.iter().map(parse).collect()).transpose().map(Option::unwrap_or_default)
    }
    fn graph_revision(value: Option<&Value>) -> Option<GraphRevision> {
        lut! { value?; Value::String(t) => Some(GraphRevision::Text(t.clone())); Value::Number(n) => n.as_i64().map(GraphRevision::Number); _ => None; }
    }
    fn append_run_options(paragraphs: &mut Vec<String>, details: &str, review_plan_first: bool) {
        if !details.trim().is_empty() { paragraphs.push(details.trim().to_owned()); }
        if review_plan_first { paragraphs.push(REVIEW_PLAN_FIRST.to_owned()); }
    }
}

/// The workflows Run a workflow offers: those with a saved plan whose name contains `query`.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn runnable_workflows(workflows: &[SavedWorkflow], query: &str) -> Vec<SavedWorkflow> {
    let q = query.trim().to_lowercase();
    workflows
        .iter()
        .filter(|w| !w.is_draft && w.name.to_lowercase().contains(&q))
        .cloned()
        .collect()
}

/// The message that runs the workflow skill for `description`.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn workflow_message(skill_prefix: &str, description: &str, review_plan_first: bool) -> String {
    let cmd = format!("{skill_prefix}{WORKFLOW_SKILL} {}", description.trim());
    choose! { review_plan_first => format!("{cmd}\n\n{REVIEW_PLAN_FIRST}"); cmd }
}

/// The message that runs one of the caller's saved workflows, which the skill loads by id.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn saved_workflow_message(
    skill_prefix: &str,
    workflow_id: &str,
    workflow_name: &str,
    details: &str,
    review_plan_first: bool,
) -> String {
    let mut ps = vec![format!(
        "Run the saved workflow \"{workflow_name}\" (ID {workflow_id})."
    )];
    append_run_options(&mut ps, details, review_plan_first);
    format!("{skill_prefix}{WORKFLOW_SKILL} {}", ps.join("\n\n"))
}

/// The message that saves the session's plan as a workflow named `name`.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn save_workflow_message(skill_prefix: &str, name: &str) -> String {
    format!(
        "{skill_prefix}{SAVE_WORKFLOW_SKILL} Save this session's plan as a workflow named \"{}\".",
        name.trim()
    )
}

#[cfg(test)]
#[path = "tests.rs"]
mod tests;
