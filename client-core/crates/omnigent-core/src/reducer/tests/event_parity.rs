//! Live event parity tests: history/stream equivalence, lifecycle aliases, usage/cost,
//! background tasks, startup/sandbox stages, children, compaction, streaming tools, and scoping.

use std::collections::BTreeMap;

use omnigent_protocol::sessions::SandboxStatus;
use omnigent_protocol::{ConversationItem, FromWire};
use serde_json::{Value, json};

use super::{Harness, conversation, events, fixture, user};
use crate::reducer::{
    ActivityKind, ChangeSet, ChangedFiles, ReducerError, Row, RowRole, SessionEventState,
    TurnStatus, display_text, project_item,
};
use crate::sandbox_state::LaunchStage;

const SESSION: &str = "fixture-session";

fn ep(name: &str) -> Vec<Value> {
    events(&format!("EventParity--{name}.jsonl"))
}
fn replay(name: &str) -> Harness {
    Harness::replay(SESSION, &format!("EventParity--{name}.jsonl"))
}
fn assistant_texts(h: &Harness) -> Vec<&str> {
    h.rows()
        .iter()
        .filter_map(|r| (r.role == RowRole::Assistant).then_some(r.text.as_str()))
        .collect()
}

#[test]
fn history_and_live_commit_match_across_all_families_and_lifecycle_aliases() {
    let p = "items/EventParity--HistoryAndLiveCommitUseSamePresentationForEveryKnownFamily.json";
    for payload in fixture(p).as_array().unwrap() {
        let item = ConversationItem::from_value(payload.clone()).unwrap();
        let expected = project_item(&item).unwrap().unwrap();
        let mut h = Harness::new(SESSION);
        let ev = json!({"type": "response.output_item.done", "item": payload});
        h.send(ev.clone());
        h.send(ev);
        assert_eq!(h.rows(), [expected]);
    }
    for alias in [false, true] {
        let ev = |s: &str| {
            if alias {
                format!("response.TaskStatus.{}", s.to_uppercase())
            } else {
                format!("response.{s}")
            }
        };
        for spec in "created:completed queued:failed in_progress:cancelled".split(' ') {
            let (start, end) = spec.split_once(':').unwrap();
            let mut h = Harness::new(SESSION);
            h.send(json!({"type": ev(start), "response": {"id": "new"}}));
            h.send_str(r#"{"type":"response.output_text.delta","delta":"Partial"}"#);
            h.send(json!({"type": ev(end), "response": {"id": "old"}}));
            assert_eq!(h.status(), TurnStatus::Running);
            h.send(json!({"type": ev(end), "response": {"id": "new"}}));
            assert!(h.status() == TurnStatus::Idle && !h.any_streaming());
            assert_eq!(assistant_texts(&h), ["Partial"]);
        }
    }
}

#[test]
fn usage_sparse_merge_hidden_costs_and_invalid_guards() {
    let usage = |h: &Harness| {
        let s = h.state();
        (s.context_tokens, s.context_window, s.total_cost_usd)
    };
    let h = replay("UsageSparseMergeReplacementAndResponseContextTokens");
    assert!(usage(&h) == (Some(120), Some(1000), Some(0.0)) && h.rows().is_empty());
    let mut hidden = Harness::new(SESSION);
    hidden.send_str(r#"{"type":"session.usage","total_cost_usd":1.25,"usage_by_model":{"large":{"input_tokens":900,"total_cost_usd":1.25}}}"#);
    hidden.send_str(r#"{"type":"session.usage","cost_hidden":true,"context_tokens":40}"#);
    let large = &hidden.state().usage_by_model.as_ref().unwrap()["large"];
    assert!(hidden.state().total_cost_usd.is_none() && large.input_tokens == Some(900));
    let mut merged = SessionEventState {
        total_cost_usd: Some(2.0),
        ..SessionEventState::default()
    };
    merged.merge(&SessionEventState {
        cost_hidden: Some(true),
        ..SessionEventState::default()
    });
    assert_eq!(merged.total_cost_usd, None);
    let mut g = Harness::new(SESSION);
    let bad = ep("InvalidUsageNeverReplacesValidNonnegativeState");
    g.send_at(&bad, 0);
    for line in &bad[1..] {
        let res = g.try_send(line.clone());
        assert!(matches!(res, Ok(_) | Err(ReducerError::Decode(_))));
        assert_eq!(usage(&g), (Some(100), Some(1000), Some(0.5)));
    }
}

#[test]
fn usage_model_ranking_cost_formatting_and_reported_modes() {
    let mut h = Harness::new(SESSION);
    h.send_str(r#"{"type":"session.usage","total_cost_usd":0.0461,"usage_by_model":{"cheap":{"input_tokens":999,"total_tokens":999,"total_cost_usd":0.001},"free":{"total_tokens":10},"dear":{"input_tokens":8303,"output_tokens":120,"total_tokens":8423,"total_cost_usd":0.0451}}}"#);
    let dets = &h.section("usage").unwrap().details;
    let det = |k: &str| dets.iter().find(|d| d.id == k).map(|d| d.text.as_str());
    let want = "model_in_use|dear;overview_cost|$0.05;overview_models|dear\t$0.05\ncheap\t<$0.01\nfree\t;overview_tokens|9432";
    for spec in want.split(';') {
        let (k, v) = spec.split_once('|').unwrap();
        assert_eq!(det(k), Some(v));
    }
    h.send_str(r#"{"type":"session.codex_approval_mode","approval_mode":"approve-for-me"}"#);
    h.send_str(r#"{"type":"session.permission_mode","permission_mode":"acceptEdits"}"#);
    let ap = h.section("approval").unwrap();
    assert!(ap.summary == "Approve For Me" && ap.details[0].text == "approve-for-me");
}

#[test]
fn background_tasks_replacement_lists_and_invalidation_events() {
    let mut h = Harness::new(SESSION);
    h.send_str(r#"{"type":"session.status","status":"waiting","background_task_count":3,"background_tasks":[{"id":"sh_1","description":"Dev server","command":"npm run dev"},{"command":"  tail -f log  "}]}"#);
    let bg = h.section("background-tasks").unwrap();
    assert!(bg.summary == "3 background tasks" && bg.details.len() == 3);
    h.send_str(r#"{"type":"session.status","status":"idle"}"#);
    assert_eq!(h.state().background_task_count, Some(3));
    h.send_str(r#"{"type":"session.status","status":"failed"}"#);
    assert_eq!(h.state().background_tasks, Some(Vec::new()));
    for pair in ep("TodosPresenceAndMCPReplacementListsClearOldEntries").chunks(2) {
        let mut sub = Harness::new(SESSION);
        sub.send_all(pair);
        let st = sub.state();
        let cleared = st.todos.as_deref() == Some(&[][..])
            || st.viewers.as_deref() == Some(&[][..])
            || st.mcp_startup.as_ref().is_some_and(BTreeMap::is_empty);
        assert!(cleared);
    }
    let mut inv = Harness::new(SESSION);
    let lines = ep("CatalogSkillsAndChangedFilesInvalidateWithoutInventedTranscript");
    for line in &lines[..3] {
        assert!(inv.send(line.clone()).effects.reconcile);
    }
    inv.send_at(&lines, 3);
    assert_eq!(inv.state().collaboration_mode.as_deref(), Some("plan"));
    let env = inv.send_at(&lines, 4).effects.changed_files_environment;
    let files = inv.state().changed_files.as_ref().unwrap();
    assert!(env.as_deref() == Some("local") && inv.rows().is_empty());
    assert_eq!(files.get("local"), Some(&ChangedFiles::Loading));
}

#[test]
fn startup_sandbox_launch_and_settled_reconciliation_transitions() {
    let stage = |h: &Harness| h.snapshot().header.sandbox_launch.as_ref().map(|l| l.stage);
    let empty = || conversation(SESSION, Vec::new());
    let mut h = Harness::new(SESSION);
    let lines = ep("StartupTransitionsRetainFailuresAndClearTransientTerminalState");
    h.send_at(&lines, 0);
    assert!(h.section("terminal-pending").is_some());
    h.send_at(&lines, 1);
    assert!(h.section("terminal-pending").is_none());
    h.send_all(&lines[2..]);
    assert_eq!(stage(&h), Some(LaunchStage::Failed));
    let sb = |x: &str| {
        format!(r#"{{"type":"session.sandbox_status","conversation_id":"{SESSION}",{x}}}"#)
    };
    let mut launch = Harness::new(SESSION);
    let first = launch.send_str(&sb(r#""stage":"provisioning","provider":"example""#));
    assert!(first.effects.reconcile && first.changes.header.is_some());
    launch.send_str(&sb(r#""stage":"failed","error":"No capacity""#));
    assert!(launch.is_noop(&sb(r#""stage":"brand_new""#)));
    let ch = launch.reducer.set_header(empty().header);
    launch.check(&ch);
    assert_eq!(stage(&launch), Some(LaunchStage::Failed));
    let mut settled = empty();
    settled.event_state.sandbox_settled = Some(true);
    launch.reconcile(settled);
    assert_eq!(stage(&launch), Some(LaunchStage::Ready));
    let mut read = empty();
    let st: SandboxStatus =
        serde_json::from_str(r#"{"stage":"cloning","provider":"example"}"#).unwrap();
    read.event_state.sandbox = Some(st);
    let from = Harness::from_snapshot(read);
    assert_eq!(stage(&from), Some(LaunchStage::Cloning));
}

#[test]
fn resources_children_and_supersession_merge_and_classify() {
    let mut res = Harness::new(SESSION);
    let lines = ep("ResourcesAreScopedAndDeletedFromActiveState");
    res.send_all(&lines[..4]);
    let has_t = |h: &Harness| {
        h.state()
            .resources
            .as_ref()
            .is_some_and(|m| m.contains_key("terminal-1"))
    };
    assert!(has_t(&res));
    res.send_at(&lines, 4);
    assert!(!has_t(&res));
    let mut ch = Harness::new(SESSION);
    let cl = ep("ChildUpdatesMergeAndSupersessionKeepsSourceConversation");
    ch.send_all(&cl[..3]);
    let entry = &ch.state().children.as_ref().unwrap()["child-1"];
    assert_eq!(entry.get("title"), Some(&json!("Child task")));
    ch.send_str(r#"{"type":"session.child_session.updated","conversation_id":"fixture-session","child_session_id":"child-1","child":{"busy":true,"pending_elicitations_count":1}}"#);
    assert_eq!(ch.section("child-child-1").unwrap().summary, "Needs you");
    ch.send_at(&cl, 3);
    let sup = ch.state().superseded_by.as_deref();
    assert_eq!(sup, Some("replacement-session"));
    let rep = replay("SettledChildrenNeverReadAsStarting");
    let labels: Vec<&str> = rep
        .reducer
        .sections()
        .iter()
        .filter_map(|s| s.id.starts_with("child-").then_some(s.summary.as_str()))
        .collect();
    assert_eq!(labels, ["Idle", "Idle", "Idle"]);
}

#[test]
fn scoping_heartbeats_display_only_unknown_redaction_and_elicitation_isolation() {
    use ActivityKind as K;
    fn pend(h: &Harness) -> Vec<&str> {
        h.snapshot()
            .pending_decisions()
            .map(|d| d.id.as_str())
            .collect()
    }
    for line in ep("SessionEventsFromOtherConversationCannotMutateSnapshot") {
        let out = Harness::new(SESSION).send(line);
        assert!(!out.effects.changed && out.changes == ChangeSet::default());
    }
    let mut hb = Harness::new(SESSION);
    let hb_lines = ep("TransportHeartbeatsNeverCreateTranscriptOrEndResponse");
    hb.send_at(&hb_lines, 0);
    for line in &hb_lines[1..] {
        assert_eq!(hb.send(line.clone()).changes, ChangeSet::default());
        assert_eq!(hb.status(), TurnStatus::Running);
    }
    let pairs = [
        (K::File, "fixture.txt"),
        (K::Retry, "Fixture retry"),
        (K::Error, "Fixture failure"),
        (K::ClientTask, "fixture-task"),
        (K::Browser, "navigate"),
        (K::Policy, "Fixture policy denial"),
    ];
    let dl = ep("DisplayOnlyEventsHaveMeaningfulTypedActivity");
    for (line, (kind, needle)) in dl.into_iter().zip(pairs) {
        let mut h = Harness::new(SESSION);
        h.send(line);
        assert!(display_text(h.find_kind(kind)).contains(needle));
    }
    let mut unk = Harness::new(SESSION);
    unk.send(json!({"type": "response.future_activity", "id": "future-event", "message": "Useful",
        "payload": {"text": "x ".repeat(20_000), "api_key": "PRIVATE_KEY", "encrypted_content": "PRIVATE_DATA"}}));
    let txt = display_text(unk.last());
    assert!(txt.contains("Useful") && txt.chars().count() < 50_000 && !txt.contains("PRIVATE_"));
    let mut el = Harness::new(SESSION);
    let el_lines = ep("ElicitationResolutionRequiresExactIDAndToolOutputCannotResolveIt");
    el.send_all(&el_lines[..3]);
    assert_eq!(pend(&el), ["approval-1"]);
    el.send_at(&el_lines, 3);
    assert_eq!(pend(&el), Vec::<&str>::new());
}

#[test]
fn compaction_tool_streaming_reasoning_interleave_and_nested_interruption() {
    for (sfx, want) in [("completed", Some(84)), ("failed", None)] {
        let mut h = Harness::with_rows(SESSION, vec![user("before", "Question")]);
        let name = format!("CompactionCompletesOrFailsWithoutChangingTranscriptMeaning--{sfx}");
        let lines = ep(&name);
        h.send_at(&lines, 0);
        assert!(h.find_kind(ActivityKind::Compaction).is_streaming);
        h.send_at(&lines, 1);
        let is_q = |r: &Row| r.role == RowRole::User && r.text == "Question";
        assert!(h.state().context_tokens == want && h.rows().iter().any(is_q));
    }
    let tool = replay("ToolOutputStreamsThenFinalCommitReplacesPreviewAndReplayDoesNotDuplicate");
    let is_res = |r: &&Row| r.activity_kind() == Some(ActivityKind::ToolResult);
    let res: Vec<_> = tool.rows().iter().filter(is_res).collect();
    assert!(res.len() == 1 && !res[0].is_streaming);
    assert!(display_text(res[0]).contains("Partial output completed"));
    let r = replay("ReasoningSummaryInterleavesWithTextAndCommitRetiresOnlyMatchingActivity");
    let clean = |row: &Row| !display_text(row).contains("PRIVATE_RAW_REASONING");
    assert!(
        assistant_texts(&r) == ["Before reasoning", "After reasoning"]
            && r.rows().iter().all(clean)
    );
    let nested = replay("NestedInterruptionSealsOnlyTheMatchingLiveTurn");
    assert!(nested.status() == TurnStatus::Idle && !nested.any_streaming());
    assert_eq!(assistant_texts(&nested), ["Partial reply"]);
}
