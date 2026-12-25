//! Saved workflows: reusable plans an agent runs step by step, the sessions that ran them, and what the Workflows pages say about them.

use serde_json::{Map, Value, json};

use crate::automation_triggers::{
    decode_trigger_prompt, split_trigger_prompt, strip_trigger_header,
};
use crate::client::json::{as_object, opt_array, opt_bool, opt_object, opt_str, req_str};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs};
use crate::session_journal::{GraphRevision, JournalEntry, PlanStep, plan_steps};

pub mod automation_runs;
pub mod graph;
pub mod proposal;
pub mod runs;

pub_consts! {
    pub const WORKFLOW_SKILL: &str = "workflow" => "The framework skill that plans and runs a workflow (`/workflow <description>`).";
    pub const SAVE_WORKFLOW_SKILL: &str = "save-workflow" => "The framework skill that saves a session's plan as a reusable workflow.";
    pub const REVIEW_PLAN_FIRST: &str = "Let me review the plan before you start the work." => "Added when the user reviews the plan before work starts.";
    pub const NAME_MAX_CHARS: usize = 80 => "The server's limit on a workflow's name, in characters.";
    pub const DESCRIPTION_MAX_CHARS: usize = 2_000 => "The server's limit on a workflow's description, in characters.";
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum RunSessionStatus { Idle, Running, Failed }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SavedWorkflow {
        pub id: String, pub name: String, pub description: String, pub is_draft: bool, pub shared_with_me: bool,
        pub owner_display_name: Option<String>, pub shareable: bool, pub created_at: i64, pub updated_at: i64,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct WorkflowDetail {
        pub workflow: SavedWorkflow, pub steps: Vec<PlanStep>, pub planning_session_id: Option<String>, pub description_source: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct WorkflowPage { pub workflows: Vec<SavedWorkflow>, pub next_cursor: Option<String> }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct RunProgress { pub total: u32, pub started: u32, pub done: u32, pub needs_input: u32, pub failed: u32 }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct RunStarter { pub session_id: String, pub title: String }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[allow(clippy::struct_excessive_bools, reason = "independent facts of the server's record, mirrored one to one")] #[allow(clippy::use_self, reason = "UniFFI names the nested runs' record type from the field as written")] pub struct WorkflowRun {
        pub id: String, pub workflow_id: String, pub plan_graph_revision: Option<GraphRevision>, pub session_id: String, pub title: String,
        pub started_at: i64, pub is_current: bool, pub session_status: RunSessionStatus, pub background_work_running: bool,
        pub sandbox_launching: bool, pub archived: bool, pub progress: RunProgress, pub steps: Vec<PlanStep>, pub statuses: Vec<JournalEntry>,
        pub workflow_name: Option<String>, pub started_by: Option<RunStarter>, pub descendant_runs: Vec<WorkflowRun>,
        pub descendant_run_count: u32, pub descendant_runs_cursor: Option<String>, pub descendant_runs_active: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct WorkflowRunPage { pub runs: Vec<WorkflowRun>, pub next_cursor: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SavedWorkflowRun { pub id: String, pub name: String, pub details: String }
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

impl WorkflowDetail {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes `GET /v1/workflows/{id}` and the answers of its writes.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "workflow")?;
            let (mut workflow, steps) = (SavedWorkflow::from_value(value)?, plan_steps(o));
            if o.get("is_draft").is_none() { workflow.is_draft = steps.is_empty(); }
            Ok(build! { Self { workflow, steps, planning_session_id: opt_str(o, "planning_session_id")?, description_source: opt_str(o, "description_source")? } })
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
    #[must_use] pub fn steps_json(steps: &[PlanStep]) -> Value => "`steps` as the server takes them." {
        Value::Array(steps.iter().map(|s| json!({"id": s.id, "name": s.name, "goal": s.goal, "depends_on": s.depends_on})).collect())
    }
    #[must_use] pub fn clone_name(name: &str, copy: u32) -> String => "The name of a workflow's `copy`th clone, cut to fit the name limit." {
        let suffix = choose! { copy <= 1 => " (copy)".to_owned(); format!(" (copy {copy})") };
        let kept: String = name.chars().take(NAME_MAX_CHARS.saturating_sub(suffix.chars().count())).collect();
        format!("{}{suffix}", kept.trim_end())
    }
    fn append_run_options(paragraphs: &mut Vec<String>, details: &str, review_plan_first: bool) {
        if !details.trim().is_empty() { paragraphs.push(details.trim().to_owned()); }
        if review_plan_first { paragraphs.push(REVIEW_PLAN_FIRST.to_owned()); }
    }
    pub(crate) fn is_workflow_id(id: &str) -> bool { id.len() == 32 && id.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) }
    #[must_use] pub fn parse_saved_workflow_run(instructions: &str) -> Option<SavedWorkflowRun> => "The saved workflow `instructions` run, such as an automation's prompt." {
        let text = instructions.trim();
        let (line, rest) = text.split_once('\n').map_or((text, None), |(l, r)| (l, Some(r)));
        let body = line.strip_prefix('/').or_else(|| line.strip_prefix('$'))?.strip_prefix("workflow Run the saved workflow \"")?.strip_suffix(").")?;
        let (name, id) = body.rsplit_once("\" (ID ")?;
        if name.is_empty() || name.contains('\r') || !is_workflow_id(id) { return None; }
        let details = lut! { rest; None => String::new(); Some(r) => r.strip_prefix('\n')?.trim().to_owned(); };
        Some(SavedWorkflowRun { id: id.to_owned(), name: name.to_owned(), details })
    }
    fn edit_workflow_plan_prompt_inner(workflow: &WorkflowDetail) -> String {
        let has_plan = !workflow.steps.is_empty();
        [
            format!("Help me {} the reusable workflow \"{}\" (ID {}).", choose! { has_plan => "edit"; "design" }, workflow.workflow.name, workflow.workflow.id),
            format!("Workflow description: {}", workflow.workflow.description),
            "This is a planning conversation. Load the existing workflow with sys_workflow_load. Explore context if useful, but do not execute the workflow or make changes to the project.".to_owned(),
            "Use sys_journal_write_plan to publish the proposed steps, and write a new plan whenever I ask for revisions. Keep step IDs stable. Do not set workflow_id on this journal plan: this conversation is for planning, not an execution run.".to_owned(),
            "Write each step's goal for me first, in plain language and short Markdown bullets, as the save-workflow skill's Step descriptions section shows: **Inputs:** (what it reads and from where, such as a Slack channel, a PR or another MCP server), **What it does:** (a few bullets) and **Outputs:** (what it produces, such as a PR link or a report). Put the exact commands, paths and flags a run needs after them, under **Details:**. A run works from the same goal, so keep those details.".to_owned(),
            "Set description on every plan you publish. Keep the current description's wording: change only what the proposed steps make inaccurate, add only what a run needs that it leaves out, and repeat it unchanged when it still fits. I review a changed description before Save plan applies it.".to_owned(),
            "The workflow already exists. Do not call sys_workflow_save or create another workflow. I will use Save plan on the workflow page to apply the proposal.".to_owned(),
            choose! { has_plan => "Read the saved plan and use it as the starting point. Ask what edits I want and wait for my answer before proposing or publishing changes. Preserve steps I haven't asked to change, and iterate with me on my requested edits."; "Draft a useful first proposal now, explain assumptions briefly, and iterate with me here." }.to_owned(),
        ].join("\n\n")
    }
}

/// The workflows whose name or description contains `query`, ignoring case.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn matching_workflows(workflows: &[SavedWorkflow], query: &str) -> Vec<SavedWorkflow> {
    let q = query.trim().to_lowercase();
    workflows
        .iter()
        .filter(|w| {
            q.is_empty()
                || w.name.to_lowercase().contains(&q)
                || w.description.to_lowercase().contains(&q)
        })
        .cloned()
        .collect()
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

/// Whether `name`, trimmed, is already one of `taken`.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn workflow_name_taken(taken: &[String], name: &str) -> bool {
    let name = name.trim();
    !name.is_empty() && taken.iter().any(|t| t == name)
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

/// The first message of a session that runs a saved workflow.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn run_saved_workflow_prompt(
    workflow_id: &str,
    workflow_name: &str,
    details: &str,
    review_plan_first: bool,
) -> String {
    let mut ps = vec![
        format!("Use the {WORKFLOW_SKILL} skill to run the saved workflow \"{workflow_name}\" (ID {workflow_id})."),
        "If the session journal already contains this workflow's plan, continue that run without writing a second starting plan.".to_owned(),
    ];
    append_run_options(&mut ps, details, review_plan_first);
    ps.join("\n\n")
}

/// The planning chat's first message (`editWorkflowPlanPrompt`).
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn edit_workflow_plan_prompt(workflow: &WorkflowDetail) -> String {
    edit_workflow_plan_prompt_inner(workflow)
}

/// The saved workflow a message runs, directly or inside a trigger's prompt.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn parse_saved_workflow_message(text: &str) -> Option<SavedWorkflowRun> {
    let instructions = decode_trigger_prompt(text).map_or_else(
        || split_trigger_prompt(strip_trigger_header(text)).user_prompt,
        |c| c.fields.instructions,
    );
    parse_saved_workflow_run(&instructions)
}

/// Whether an automation whose prompt is `prompt` runs the saved workflow `workflow_id`.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn prompt_runs_workflow(prompt: &str, workflow_id: &str) -> bool {
    parse_saved_workflow_message(prompt).is_some_and(|run| run.id == workflow_id)
}

#[cfg(test)]
#[path = "tests.rs"]
mod tests;
