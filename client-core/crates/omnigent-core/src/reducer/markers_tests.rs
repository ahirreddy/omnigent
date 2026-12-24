//! Subagent, task, and plan journal marker projection tests.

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
fn subagent_markers_name_phase_status_and_reject_invalid_receipts() {
    fn sub(ev: &str, raw: &str) -> Option<Marker> {
        marker(&receipt(ev, "session", "child-1", raw))
    }
    let m = sub("session.subagent.delegated", r#"{"title":"Explore auth"}"#).unwrap();
    assert!(m.kind == ActivityKind::SubagentMarker && m.text == "Started Explore auth");
    assert_eq!(m.details[0].text, "child-1");
    let cases = "completed:Completed failed:Failed killed:Stopped cancelled:Stopped :Completed";
    for spec in cases.split(' ') {
        let (st, label) = spec.split_once(':').unwrap();
        let ex = if st.is_empty() {
            String::new()
        } else {
            format!(r#","status":"{st}""#)
        };
        let raw = format!(r#"{{"title":"Explore auth"{ex}}}"#);
        let m = sub("session.subagent.returned", &raw).unwrap();
        assert!(m.title == label && m.summary == "Explore auth" && m.status == "returned");
    }
    let m = sub("session.subagent.delegated", r#"{"title":"  "}"#).unwrap();
    assert!(m.title == "Started" && m.summary == "Sub-agent" && m.status == "delegated");
    let bad = "session.subagent.delegated|session|;session.subagent.delegated|terminal|t;session.resource.created|session|child-1";
    for spec in bad.split(';') {
        let p: Vec<&str> = spec.split('|').collect();
        assert_eq!(marker(&receipt(p[0], p[1], p[2], "{}")), None);
    }
}

#[test]
fn task_markers_lead_with_status_and_reject_invalid_receipts() {
    fn task(id: &str, raw: &str) -> Option<Marker> {
        marker(&receipt("session.journal.task", "journal", id, raw))
    }
    let cases = "started|Started;done|Completed;failed|Failed;needs_input|Waiting for you on";
    for spec in cases.split(';') {
        let (st, label) = spec.split_once('|').unwrap();
        let raw =
            format!(r#"{{"name":"Write tests","status":"{st}","entry_id":null,"native":true}}"#);
        let m = task("task-1", &raw).unwrap();
        assert!(m.title == label && m.summary == "Write tests" && m.status == st);
    }
    let raw = r#"{"name":"","status":"done","text":"PR merged","entry_id":"e7","native":false}"#;
    let m = task("propose", raw).unwrap();
    let details: Vec<&str> = m.details.iter().map(|d| d.text.as_str()).collect();
    assert_eq!(details, ["propose", "PR merged", "The plan", "journal-e7"]);
    assert_eq!(task("t", r#"{"status":"paused"}"#), None);
    let ck = receipt(
        "session.journal.checkpoint",
        "journal",
        "e1",
        r#"{"entry_id":"e1"}"#,
    );
    assert_eq!(marker(&ck), None);
}

#[test]
fn plan_lines_match_web_formatting() {
    let plan =
        |raw: &str| marker(&receipt("session.journal.plan", "journal", "e1", raw)).map(|m| m.title);
    for case in [
        r#""change":"made","name":"Ship it","tasks":5|Made a plan: Ship it · 5 tasks"#,
        r#""change":"replaced","name":"Plan B","tasks":1|Replaced the plan with Plan B · 1 task"#,
        r#""change":"renamed","name":"Ship it now","tasks":5|Renamed the plan to Ship it now"#,
        r#""change":"updated","name":"Ship it","tasks":6,"added":["Docs"],"removed":["Old"]|Updated the plan: added Docs, removed Old"#,
        r#""change":"updated","name":"Ship it","tasks":9,"added":["A","B","C","D"]|Updated the plan: added 4 tasks"#,
    ] {
        let (extra, want) = case.split_once('|').unwrap();
        let got = plan(&format!(r#"{{"entry_id":"e1",{extra}}}"#));
        assert_eq!(got.as_deref(), Some(want));
    }
    let no_entry = plan(r#"{"change":"made","name":"No entry","tasks":1}"#);
    assert_eq!(no_entry, None);
}
