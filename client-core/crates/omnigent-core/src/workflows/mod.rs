//! Saved workflows: reusable plans an agent runs step by step.

use serde_json::Value;

use crate::json::Obj;
use crate::macros::{choose, decode_obj, methods, pub_consts, pub_structs};

pub_consts! {
    pub const WORKFLOW_SKILL: &str = "workflow" => "The framework skill that plans and runs a workflow (`/workflow <description>`).";
    pub const SAVE_WORKFLOW_SKILL: &str = "save-workflow" => "The framework skill that saves a session's plan as a reusable workflow.";
    pub const REVIEW_PLAN_FIRST: &str = "Let me review the plan before you start the work." => "Added when the user reviews the plan before work starts.";
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SavedWorkflow {
        pub id: String, pub name: String, pub description: String, pub is_draft: bool, pub shared_with_me: bool,
        pub owner_display_name: Option<String>, pub shareable: bool, pub created_at: i64, pub updated_at: i64,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct WorkflowPage { pub workflows: Vec<SavedWorkflow>, pub next_cursor: Option<String> }
}

impl SavedWorkflow {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes a workflow.\n# Errors\nA description of the first field with the wrong shape." {
            let o = Obj::of(value, "workflow")?;
            decode_obj! { o => Self {
                id: req_str, name: req_str, description: str_or, is_draft: bool,
                shared_with_me = o.str("viewer_role")?.as_deref() == Some("viewer"),
                owner_display_name: trimmed, shareable: bool_or("shareable", true),
                created_at: i64, updated_at: i64,
            } }
        }
        #[must_use] pub fn shared_by(&self) -> Option<String> => "Who shared it, for \"Shared by …\": the owner's name, else \"someone else\"." {
            self.shared_with_me.then(|| self.owner_display_name.clone().unwrap_or_else(|| "someone else".to_owned()))
        }
    }
}

impl WorkflowPage {
    methods! {
        pub fn from_owned_value(value: &Value) -> Result<Self, String> => "Decodes a page of the caller's own workflows.\n# Errors\nA description of the first field with the wrong shape." {
            let o = Obj::of(value, "workflow list")?;
            let has_more = o.bool("has_more")?;
            let cursor = o.str("next_cursor")?.or(o.str("last_id")?);
            Ok(Self { workflows: o.list("data", SavedWorkflow::from_value)?, next_cursor: choose! { has_more => cursor; None } })
        }
        pub fn from_shared_value(value: &Value) -> Result<Self, String> => "Decodes a page of the workflows shared with the caller.\n# Errors\nA description of the first field with the wrong shape." {
            let o = Obj::of(value, "shared workflow list")?;
            let workflows = o.list("data", SavedWorkflow::from_value)?.into_iter().map(|w| SavedWorkflow { shared_with_me: true, ..w }).collect();
            Ok(Self { workflows, next_cursor: o.str("next_cursor")? })
        }
    }
}

methods! {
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

#[cfg(test)]
#[path = "tests.rs"]
mod tests;
