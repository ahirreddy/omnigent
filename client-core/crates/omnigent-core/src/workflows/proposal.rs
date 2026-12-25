//! The planning chat's proposal on a workflow's page: its steps, a description to review, and what Save plan and an edited description write (`web/src/pages/WorkflowDetailPage.tsx`).

use super::WorkflowDetail;
use crate::macros::{pub_enums, pub_structs};
use crate::session_journal::{JournalEntry, PlanStep, current_plan};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SourcePosition { Unknown, Elsewhere, At(#[cfg_attr(feature = "uniffi", uniffi(name = "position"))] i64) }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum DescriptionEdit { Blank, KeepCurrent, UseProposed, Write(#[cfg_attr(feature = "uniffi", uniffi(name = "description"))] String) }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PlanProposal { pub entry_id: String, pub steps: Vec<PlanStep>, pub proposed_description: Option<String>, pub new_description: Option<String>, pub has_changes: bool }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct DescriptionWrite { pub description: String, pub expected_description: String, pub description_source: String }
}

/// The entry id to place with [`SourcePosition`], when the description has a source the read journal doesn't hold.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn description_source_to_place(
    workflow: &WorkflowDetail,
    entries: &[JournalEntry],
) -> Option<String> {
    let source = workflow.description_source.as_ref()?;
    (!entries.iter().any(|entry| &entry.id == source)).then(|| source.clone())
}

fn step_signature(steps: &[PlanStep]) -> Vec<(&str, &str, Option<&str>, &[String])> {
    steps
        .iter()
        .map(|step| {
            (
                step.id.as_str(),
                step.name.as_str(),
                step.goal.as_deref(),
                step.depends_on.as_slice(),
            )
        })
        .collect()
}

/// The planning chat's current proposal for `workflow`, from its journal `entries`.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "workflow_plan_proposal"))]
pub fn plan_proposal(
    workflow: &WorkflowDetail,
    entries: &[JournalEntry],
    source_position: SourcePosition,
) -> Option<PlanProposal> {
    let proposal = current_plan(entries)?;
    let source = workflow.description_source.as_deref();
    let source_at = source.map(|source| {
        entries
            .iter()
            .find(|entry| entry.id == source)
            .map_or(source_position, |entry| SourcePosition::At(entry.position))
    });
    let is_newer = match source_at {
        None | Some(SourcePosition::Elsewhere) => {
            proposal.created_at > workflow.workflow.updated_at
        }
        Some(SourcePosition::Unknown) => false,
        Some(SourcePosition::At(position)) => proposal.position > position,
    };
    let proposed_description = is_newer
        .then(|| proposal.plan_description().map(str::to_owned))
        .flatten();
    let has_steps = !proposal.steps.is_empty();
    let new_description = proposed_description
        .clone()
        .filter(|description| has_steps && *description != workflow.workflow.description);
    let has_changes = has_steps
        && (step_signature(&proposal.steps) != step_signature(&workflow.steps)
            || new_description.is_some());
    Some(PlanProposal {
        entry_id: proposal.id.clone(),
        steps: proposal.steps.clone(),
        proposed_description,
        new_description,
        has_changes,
    })
}

/// What Save plan writes: the proposal's steps and, with a proposed description, the one the user chose.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn plan_save_description(
    workflow: &WorkflowDetail,
    proposal: &PlanProposal,
    use_proposed: bool,
) -> Option<DescriptionWrite> {
    let proposed = proposal.proposed_description.as_ref()?;
    let kept = proposal.new_description.is_some() && !use_proposed;
    Some(DescriptionWrite {
        description: if kept {
            workflow.workflow.description.clone()
        } else {
            proposed.clone()
        },
        expected_description: workflow.workflow.description.clone(),
        description_source: proposal.entry_id.clone(),
    })
}

/// What saving `draft` does while the workflow says `current` and a proposal offers `proposed`.
#[must_use]
pub fn description_edit(draft: &str, current: &str, proposed: Option<&str>) -> DescriptionEdit {
    let next = draft.trim();
    if next.is_empty() {
        DescriptionEdit::Blank
    } else if next == current {
        DescriptionEdit::KeepCurrent
    } else if proposed == Some(next) {
        DescriptionEdit::UseProposed
    } else {
        DescriptionEdit::Write(next.to_owned())
    }
}
