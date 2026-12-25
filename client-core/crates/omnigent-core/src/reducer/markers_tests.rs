//! Subagent, task, and plan journal marker projection tests.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;

fn receipt(ev: &str, ty: &str, id: &str, raw: &str) -> ResourceEventData {
    let resource = serde_json::from_str::<Value>(raw)
        .unwrap()
        .as_object()
        .cloned();
    ResourceEventData {
        event_type: ev.into(),
        resource_id: id.into(),
        resource_type: ty.into(),
        resource,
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
    assert!(m.kind == ActivityKind::SubagentMarker && m.text == "Started Explore");
    for (st, label) in [
        ("completed", "Completed"),
        ("failed", "Failed"),
        ("killed", "Stopped"),
    ] {
        let raw = format!(r#"{{"title":"Explore","status":"{st}"}}"#);
        let m = marker(&receipt(
            "session.subagent.returned",
            "session",
            "child-1",
            &raw,
        ))
        .unwrap();
        assert!(m.title == label && m.status == "returned");
    }
    assert_eq!(
        marker(&receipt(
            "session.subagent.delegated",
            "terminal",
            "t",
            "{}"
        )),
        None
    );
    let task_raw =
        r#"{"name":"","status":"done","text":"PR merged","entry_id":"e7","native":false}"#;
    let tm = marker(&receipt(
        "session.journal.task",
        "journal",
        "propose",
        task_raw,
    ))
    .unwrap();
    let details: Vec<&str> = tm.details.iter().map(|d| d.text.as_str()).collect();
    assert!(
        tm.title == "Completed" && details == ["propose", "PR merged", "The plan", "journal-e7"]
    );
    assert_eq!(
        marker(&receipt(
            "session.journal.task",
            "journal",
            "t",
            r#"{"status":"paused"}"#
        )),
        None
    );
    for (extra, want) in [
        (
            r#""change":"made","name":"Ship it","tasks":5"#,
            "Made a plan: Ship it · 5 tasks",
        ),
        (
            r#""change":"replaced","name":"Plan B","tasks":1"#,
            "Replaced the plan with Plan B · 1 task",
        ),
        (
            r#""change":"updated","name":"Ship","tasks":6,"added":["Docs"],"removed":["Old"]"#,
            "Updated the plan: added Docs, removed Old",
        ),
        (
            r#""change":"updated","name":"Ship","tasks":9,"added":["A","B","C","D"]"#,
            "Updated the plan: added 4 tasks",
        ),
    ] {
        let raw = format!(r#"{{"entry_id":"e1",{extra}}}"#);
        let got = marker(&receipt("session.journal.plan", "journal", "e1", &raw)).map(|m| m.title);
        assert_eq!(got.as_deref(), Some(want));
    }
    let no_e = receipt(
        "session.journal.plan",
        "journal",
        "e1",
        r#"{"change":"made","name":"X","tasks":1}"#,
    );
    assert_eq!(marker(&no_e), None);
}
