//! Read-only question and plan cards reconstructed from persisted tool calls and results.

use std::collections::{BTreeMap, BTreeSet};

use omnigent_protocol::display::safe_display_str;
use omnigent_protocol::items::ToolOutput;
use omnigent_protocol::{ConversationItem, ItemData};
use serde_json::Value;

use crate::reducer::{Activity, ActivityKind, DetailSection, Row, RowRole};

pub(super) fn tool_outputs<'a>(
    items: impl Iterator<Item = &'a ConversationItem>,
) -> BTreeMap<&'a str, &'a ToolOutput> {
    items
        .filter_map(|item| {
            let ItemData::FunctionCallOutput(result) = &item.data else {
                return None;
            };
            Some((result.call_id.as_deref()?, &result.output))
        })
        .collect()
}

pub(super) fn answered_card(
    item: &ConversationItem,
    outputs: &BTreeMap<&str, &ToolOutput>,
) -> Option<Row> {
    let ItemData::FunctionCall(call) = &item.data else {
        return None;
    };
    if !matches!(call.name.as_str(), "AskUserQuestion" | "ExitPlanMode") {
        return None;
    }
    let ToolOutput::Text(output) = outputs.get(call.call_id.as_deref()?)? else {
        return None;
    };
    // Malformed or incomplete pairs keep their ordinary tool rows.
    let Ok(arguments) = serde_json::from_str::<Value>(&call.arguments) else {
        return None;
    };
    let (title, status, details) = if call.name == "AskUserQuestion" {
        let answers = question_answers(arguments.get("questions")?.as_array()?, output);
        if answers.is_empty() {
            return None;
        }
        ("Questions answered", "submitted", answers)
    } else {
        let plan = arguments.get("plan")?.as_str()?.trim();
        if plan.is_empty() {
            return None;
        }
        let mut details = vec![DetailSection::new(
            "plan",
            "Plan",
            safe_display_str(plan),
            false,
        )];
        if output.starts_with("User has approved your plan") {
            ("Plan approved", "approved", details)
        } else {
            if !output.is_empty() {
                details.push(DetailSection::new(
                    "feedback",
                    "Feedback",
                    safe_display_str(output),
                    false,
                ));
            }
            ("Plan rejected", "declined", details)
        }
    };
    let mut row = Row::text(format!("{}:answer", item.id), RowRole::Tool, title);
    row.response_id.clone_from(&item.response_id);
    row.created_at = item.created_at;
    row.agent.clone_from(&call.agent);
    row.activity = Some(Activity {
        kind: ActivityKind::AnsweredDecision,
        title: title.to_owned(),
        summary: String::new(),
        status: Some(status.to_owned()),
        details,
    });
    Some(row)
}

fn question_answers(questions: &[Value], output: &str) -> Vec<DetailSection> {
    // Neither questions nor answers escape quotes. Only a known question starts the next pair.
    let mut seen = BTreeSet::new();
    let markers: Vec<_> = questions
        .iter()
        .filter_map(|question| {
            let question = question.get("question")?.as_str()?;
            if question.is_empty() || !seen.insert(question) {
                return None;
            }
            Some((question, format!("\"{question}\"=\"")))
        })
        .collect();
    let ends: BTreeSet<_> = markers
        .iter()
        .filter_map(|(_, marker)| output.find(&format!("\", {marker}")))
        .collect();
    markers
        .iter()
        .enumerate()
        .filter_map(|(index, (question, marker))| {
            let start = output.find(marker)? + marker.len();
            let end = ends
                .range(start..)
                .next()
                .copied()
                .or_else(|| output.rfind('"').filter(|end| *end >= start))
                .unwrap_or(output.len());
            let answer = output.get(start..end)?;
            Some(DetailSection::new(
                &format!("question-{index}"),
                &safe_display_str(question),
                safe_display_str(answer),
                false,
            ))
        })
        .collect()
}
