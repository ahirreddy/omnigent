//! Chat markers the server writes as `resource_event` items: a sub-agent's start and end (`omnigent/server/subagent_activity.py`), and a task's start or end or a plan change (`omnigent/server/journal_markers.py`).

use omnigent_protocol::items::ResourceEventData;
use serde_json::{Map, Value};

use super::presentation::{TITLE_CHARS, bounded};
use super::state::{ActivityKind, DetailSection};
use crate::macros::{build, choose, fmt, lut, methods, pub_consts, pub_structs, str_table};
use crate::session_journal::tasks::{journal_marker_id, todo_marker_id};

pub_consts! {
    pub(super) const JOURNAL_RESOURCE: &str = "journal";
    const NAMES_IN_A_LINE: usize = 3;
    pub(super) const MARKER_DETAIL: &str = "marker";
}
pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub(super) struct Marker {
        pub(super) kind: ActivityKind, pub(super) title: String, pub(super) summary: String,
        pub(super) status: String, pub(super) details: Vec<DetailSection>, pub(super) text: String,
    }
}

fn string<'a>(fields: Option<&'a Map<String, Value>>, key: &str) -> Option<&'a str> {
    fields?.get(key).and_then(Value::as_str)
}

methods! {
    pub(super) fn marker(resource: &ResourceEventData) -> Option<Marker> {
        subagent_marker(resource).or_else(|| task_marker(resource)).or_else(|| plan_marker(resource))
    }
    fn details(items: &[(&str, &str, &str, bool)]) -> Vec<DetailSection> {
        items.iter().filter(|(_, _, t, _)| !t.is_empty()).map(|(id, title, t, code)| DetailSection::new(id, title, bounded(t, TITLE_CHARS), *code)).collect()
    }
    fn subagent_marker(resource: &ResourceEventData) -> Option<Marker> {
        let phase = str_table!(resource.event_type.as_str(); "session.subagent.delegated" => "delegated", "session.subagent.returned" => "returned",)?;
        if resource.resource_type != "session" || resource.resource_id.is_empty() { return None; }
        let fields = resource.resource.as_ref();
        let title = string(fields, "title").filter(|t| !t.trim().is_empty()).unwrap_or("Sub-agent");
        let status = string(fields, "status");
        let label = lut! { (phase, status); ("delegated", _) => "Started"; (_, Some("failed")) => "Failed"; (_, Some("cancelled" | "killed" | "stopped")) => "Stopped"; _ => "Completed"; };
        Some(build! { Marker {
            kind: ActivityKind::SubagentMarker, title: label.to_owned(), summary: title.to_owned(), status: phase.to_owned(),
            details: details(&[("session", "Session", &resource.resource_id, true), ("status", "Status", status.unwrap_or_default(), false)]),
            text: fmt! { "{label} {title}" },
        } })
    }
    fn task_marker(resource: &ResourceEventData) -> Option<Marker> {
        if resource.resource_type != JOURNAL_RESOURCE || resource.event_type != "session.journal.task" || resource.resource_id.is_empty() { return None; }
        let fields = resource.resource.as_ref();
        let status = string(fields, "status")?;
        let label = str_table!(status; "started" => "Started", "done" => "Completed", "failed" => "Failed", "needs_input" => "Waiting for you on",)?;
        let name = string(fields, "name").filter(|n| !n.is_empty()).unwrap_or(&resource.resource_id);
        let native = fields.and_then(|f| f.get("native")) == Some(&Value::Bool(true));
        let marker_id = string(fields, "entry_id").filter(|e| !e.is_empty()).map_or_else(|| todo_marker_id(&resource.resource_id, status), journal_marker_id);
        Some(build! { Marker {
            kind: ActivityKind::TaskMarker, title: label.to_owned(), summary: name.to_owned(), status: status.to_owned(),
            details: details(&[
                ("task", "Task", &resource.resource_id, true), ("text", "Note", string(fields, "text").unwrap_or_default(), false),
                ("list", "List", choose! { native => "The agent's tasks"; "The plan" }, false), (MARKER_DETAIL, "Marker", &marker_id, true),
            ]),
            text: fmt! { "{label} {name}" },
        } })
    }
    fn names(fields: Option<&Map<String, Value>>, key: &str) -> Vec<String> {
        fields.and_then(|f| f.get(key)).and_then(Value::as_array).map(|a| a.iter().filter_map(Value::as_str).map(str::to_owned).collect()).unwrap_or_default()
    }
    fn changed_tasks(names: &[String], verb: &str) -> String {
        lut! { names.len(); 0 => String::new(); n if n > NAMES_IN_A_LINE => fmt! { "{verb} {n} tasks" }; _ => fmt! { "{verb} {}", names.join(", ") }; }
    }
    fn plan_text(change: &str, fields: Option<&Map<String, Value>>) -> Option<String> {
        let name = string(fields, "name").unwrap_or_default();
        let tasks = fields.and_then(|f| f.get("tasks")).and_then(Value::as_i64).unwrap_or(0);
        let count = fmt! { "{tasks} {}", choose! { tasks == 1 => "task"; "tasks" } };
        Some(lut! { change;
            "made" => fmt! { "Made a plan: {name} \u{00B7} {count}" };
            "replaced" => fmt! { "Replaced the plan with {name} \u{00B7} {count}" };
            "renamed" => fmt! { "Renamed the plan to {name}" };
            "updated" => {
                let changes: Vec<String> = [changed_tasks(&names(fields, "added"), "added"), changed_tasks(&names(fields, "removed"), "removed")].into_iter().filter(|c| !c.is_empty()).collect();
                choose! { changes.is_empty() => "Updated the plan".to_owned(); fmt! { "Updated the plan: {}", changes.join(", ") } }
            };
            _ => return None;
        })
    }
    fn plan_marker(resource: &ResourceEventData) -> Option<Marker> {
        if resource.resource_type != JOURNAL_RESOURCE || resource.event_type != "session.journal.plan" { return None; }
        let fields = resource.resource.as_ref();
        let entry = string(fields, "entry_id").filter(|e| !e.is_empty())?;
        let text = plan_text(string(fields, "change")?, fields)?;
        Some(build! { Marker {
            kind: ActivityKind::TaskMarker, title: text.clone(), summary: String::new(), status: "plan".to_owned(),
            details: details(&[("entry", "Plan entry", entry, true), (MARKER_DETAIL, "Marker", &journal_marker_id(entry), true)]),
            text,
        } })
    }
}

#[cfg(test)]
#[path = "markers_tests.rs"]
mod tests;
