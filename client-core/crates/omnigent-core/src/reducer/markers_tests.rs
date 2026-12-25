//! Subagent, task, and plan journal marker projection tests.

use super::*;
use crate::testing::{asserts, eqs, for_cases};
fn receipt(ev: &str, ty: &str, id: &str, raw: &str) -> ResourceEventData {
    ResourceEventData {
        event_type: ev.into(),
        resource_id: id.into(),
        resource_type: ty.into(),
        resource: serde_json::from_str::<Value>(raw)
            .unwrap()
            .as_object()
            .cloned(),
    }
}

#[test]
fn subagent_task_and_plan_markers() {
    let m = marker(&receipt(
        "session.subagent.delegated",
        "session",
        "child-1",
        r#"{"title":"Explore"}"#,
    ))
    .unwrap();
    for_cases! { (st, label) in { ("completed", "Completed"); ("failed", "Failed"); ("killed", "Stopped"); } {
        let rm = marker(&receipt("session.subagent.returned", "session", "child-1", &format!(r#"{{"title":"Explore","status":"{st}"}}"#))).unwrap();
        asserts! { rm.title == label; rm.status == "returned"; }
    } }
    let tm = marker(&receipt(
        "session.journal.task",
        "journal",
        "propose",
        r#"{"name":"","status":"done","text":"PR merged","entry_id":"e7","native":false}"#,
    ))
    .unwrap();
    for_cases! { (extra, want) in {
        (r#""change":"made","name":"Ship it","tasks":5"#, "Made a plan: Ship it · 5 tasks");
        (r#""change":"replaced","name":"Plan B","tasks":1"#, "Replaced the plan with Plan B · 1 task");
        (r#""change":"updated","name":"Ship","tasks":6,"added":["Docs"],"removed":["Old"]"#, "Updated the plan: added Docs, removed Old");
        (r#""change":"updated","name":"Ship","tasks":9,"added":["A","B","C","D"]"#, "Updated the plan: added 4 tasks");
    } { assert_eq!(marker(&receipt("session.journal.plan", "journal", "e1", &format!(r#"{{"entry_id":"e1",{extra}}}"#))).map(|x| x.title).as_deref(), Some(want)); } }
    eqs! {
        (m.kind, m.text.as_str(), tm.title.as_str()) => (ActivityKind::SubagentMarker, "Started Explore", "Completed");
        tm.details.iter().map(|d| d.text.as_str()).collect::<Vec<_>>() => ["propose", "PR merged", "The plan", "journal-e7"];
        marker(&receipt("session.subagent.delegated", "terminal", "t", "{}")) => None;
        marker(&receipt("session.journal.task", "journal", "t", r#"{"status":"paused"}"#)) => None;
        marker(&receipt("session.journal.plan", "journal", "e1", r#"{"change":"made","name":"X","tasks":1}"#)) => None;
    }
}
