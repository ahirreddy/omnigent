//! Subagent, task, and plan journal marker projection tests.

use serde_json::json;

use super::*;

fn receipt(event_type: &str, resource_type: &str, id: &str, resource: Value) -> ResourceEventData {
    ResourceEventData {
        event_type: event_type.to_owned(),
        resource_id: id.to_owned(),
        resource_type: resource_type.to_owned(),
        resource: match resource {
            Value::Object(fields) => Some(fields),
            _ => None,
        },
    }
}

fn line(resource: &ResourceEventData) -> Option<(String, String, String)> {
    marker(resource).map(|marker| (marker.title, marker.summary, marker.status))
}

fn owned(title: &str, summary: &str, status: &str) -> (String, String, String) {
    (title.to_owned(), summary.to_owned(), status.to_owned())
}

#[test]
fn subagent_markers_name_phase_status_and_reject_invalid_receipts() {
    let delegated = marker(&receipt(
        "session.subagent.delegated",
        "session",
        "child-1",
        json!({"title": "Explore auth"}),
    ))
    .expect("marker");
    assert_eq!(delegated.kind, ActivityKind::SubagentMarker);
    assert_eq!(delegated.text, "Started Explore auth");
    assert_eq!(delegated.details[0].text, "child-1");

    for (resource, label) in [
        (
            json!({"title": "Explore auth", "status": "completed"}),
            "Completed",
        ),
        (
            json!({"title": "Explore auth", "status": "failed"}),
            "Failed",
        ),
        (
            json!({"title": "Explore auth", "status": "killed"}),
            "Stopped",
        ),
        (
            json!({"title": "Explore auth", "status": "cancelled"}),
            "Stopped",
        ),
        (json!({"title": "Explore auth"}), "Completed"),
    ] {
        let returned = receipt("session.subagent.returned", "session", "child-1", resource);
        assert_eq!(
            line(&returned),
            Some(owned(label, "Explore auth", "returned"))
        );
    }
    assert_eq!(
        line(&receipt(
            "session.subagent.delegated",
            "session",
            "child-1",
            json!({"title": "  "}),
        )),
        Some(owned("Started", "Sub-agent", "delegated"))
    );
    for broken in [
        receipt("session.subagent.delegated", "session", "", json!({})),
        receipt("session.subagent.delegated", "terminal", "t", json!({})),
        receipt("session.resource.created", "session", "child-1", json!({})),
    ] {
        assert_eq!(marker(&broken), None);
    }
}

#[test]
fn task_markers_lead_with_status_and_reject_invalid_receipts() {
    for (status, label) in [
        ("started", "Started"),
        ("done", "Completed"),
        ("failed", "Failed"),
        ("needs_input", "Waiting for you on"),
    ] {
        let todo = receipt(
            "session.journal.task",
            "journal",
            "task-1",
            json!({"name": "Write tests", "status": status, "entry_id": null, "native": true}),
        );
        assert_eq!(line(&todo), Some(owned(label, "Write tests", status)));
    }
    let plan_task = marker(&receipt(
        "session.journal.task",
        "journal",
        "propose",
        json!({"name": "", "status": "done", "text": "PR merged", "entry_id": "e7", "native": false}),
    ))
    .expect("plan task");
    let details: Vec<&str> = plan_task
        .details
        .iter()
        .map(|detail| detail.text.as_str())
        .collect();
    assert_eq!(details, ["propose", "PR merged", "The plan", "journal-e7"]);

    for broken in [
        receipt(
            "session.journal.task",
            "journal",
            "t",
            json!({"status": "paused"}),
        ),
        receipt(
            "session.journal.checkpoint",
            "journal",
            "e1",
            json!({"entry_id": "e1"}),
        ),
    ] {
        assert_eq!(marker(&broken), None);
    }
}

#[test]
fn plan_lines_match_web_formatting() {
    let plan = |resource: Value| {
        line(&receipt("session.journal.plan", "journal", "e1", resource)).map(|(title, _, _)| title)
    };
    for (resource, expected) in [
        (
            json!({"change": "made", "name": "Ship it", "tasks": 5, "entry_id": "e1"}),
            Some("Made a plan: Ship it \u{00B7} 5 tasks"),
        ),
        (
            json!({"change": "replaced", "name": "Plan B", "tasks": 1, "entry_id": "e1"}),
            Some("Replaced the plan with Plan B \u{00B7} 1 task"),
        ),
        (
            json!({"change": "renamed", "name": "Ship it now", "tasks": 5, "entry_id": "e1"}),
            Some("Renamed the plan to Ship it now"),
        ),
        (
            json!({"change": "updated", "name": "Ship it", "tasks": 6, "added": ["Docs"], "removed": ["Old"], "entry_id": "e1"}),
            Some("Updated the plan: added Docs, removed Old"),
        ),
        (
            json!({"change": "updated", "name": "Ship it", "tasks": 9, "added": ["A", "B", "C", "D"], "entry_id": "e1"}),
            Some("Updated the plan: added 4 tasks"),
        ),
        (
            json!({"change": "made", "name": "No entry", "tasks": 1}),
            None,
        ),
    ] {
        assert_eq!(plan(resource), expected.map(str::to_owned));
    }
}
