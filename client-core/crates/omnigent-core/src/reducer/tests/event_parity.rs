//! Live event parity tests: history/stream equivalence, lifecycle aliases, usage/cost,
//! background tasks, startup/sandbox stages, children, compaction, streaming tools, and scoping.

use omnigent_protocol::sessions::{SandboxStage, SandboxStatus};
use omnigent_protocol::{ConversationItem, FromWire};
use serde_json::{Value, json};

use super::{Harness, conversation, events, fixture, header, user};
use crate::reducer::{
    ActivityKind, ChangedFiles, ReducerError, RowRole, SessionEventState, TurnStatus, display_text,
    project_item,
};
use crate::sandbox_state::LaunchStage;

const SESSION: &str = "fixture-session";

#[test]
fn history_and_live_commit_match_across_all_families_and_lifecycle_aliases() {
    let items = fixture(
        "items/EventParity--HistoryAndLiveCommitUseSamePresentationForEveryKnownFamily.json",
    );
    for payload in items.as_array().expect("item list") {
        let item = ConversationItem::from_value(payload.clone()).expect("decodes");
        let expected = project_item(&item).expect("projects").expect("visible");
        let mut harness = Harness::new(SESSION);
        let event = json!({"type": "response.output_item.done", "item": payload});
        harness.send(event.clone());
        harness.send(event);
        assert_eq!(harness.snapshot().rows, vec![expected]);
    }

    for alias in [false, true] {
        let ev = |suffix: &str| {
            if alias {
                format!("response.TaskStatus.{}", suffix.to_uppercase())
            } else {
                format!("response.{suffix}")
            }
        };
        for (start, end) in [
            ("created", "completed"),
            ("queued", "failed"),
            ("in_progress", "cancelled"),
        ] {
            let mut harness = Harness::new(SESSION);
            harness.send(json!({"type": ev(start), "response": {"id": "new"}}));
            harness.send(json!({"type": "response.output_text.delta", "delta": "Partial"}));
            harness.send(json!({"type": ev(end), "response": {"id": "old"}}));
            assert_eq!(harness.snapshot().header.status, TurnStatus::Running);
            harness.send(json!({"type": ev(end), "response": {"id": "new"}}));
            assert_eq!(harness.snapshot().header.status, TurnStatus::Idle);
            assert_eq!(harness.assistant_texts(), ["Partial"]);
            assert!(!harness.snapshot().rows.iter().any(|row| row.is_streaming));
        }
    }
}

#[test]
fn usage_sparse_merge_hidden_costs_and_invalid_guards() {
    let mut harness = Harness::new(SESSION);
    let lines = events("EventParity--UsageSparseMergeReplacementAndResponseContextTokens.jsonl");
    harness.send_all(&lines);
    let state = &harness.snapshot().event_state;
    assert_eq!(
        (
            state.context_tokens,
            state.context_window,
            state.total_cost_usd
        ),
        (Some(120), Some(1000), Some(0.0))
    );
    assert_eq!(harness.snapshot().rows, []);

    let mut hidden = Harness::new(SESSION);
    hidden.send(json!({"type": "session.usage", "total_cost_usd": 1.25,
        "usage_by_model": {"large": {"input_tokens": 900, "total_cost_usd": 1.25}}}));
    hidden.send(json!({"type": "session.usage", "cost_hidden": true, "context_tokens": 40}));
    assert_eq!(hidden.snapshot().event_state.total_cost_usd, None);
    assert_eq!(
        hidden
            .snapshot()
            .event_state
            .usage_by_model
            .as_ref()
            .unwrap()["large"]
            .input_tokens,
        Some(900)
    );
    let mut merged = SessionEventState {
        total_cost_usd: Some(2.0),
        ..SessionEventState::default()
    };
    merged.merge(&SessionEventState {
        cost_hidden: Some(true),
        ..SessionEventState::default()
    });
    assert_eq!(merged.total_cost_usd, None);

    let mut guarded = Harness::new(SESSION);
    let bad = events("EventParity--InvalidUsageNeverReplacesValidNonnegativeState.jsonl");
    guarded.send(bad[0].clone());
    for line in &bad[1..] {
        assert!(
            matches!(
                guarded.try_send(line.clone()),
                Ok(_) | Err(ReducerError::Decode(_))
            ),
            "{line}"
        );
        let st = &guarded.snapshot().event_state;
        assert_eq!(
            (st.context_tokens, st.context_window, st.total_cost_usd),
            (Some(100), Some(1000), Some(0.5))
        );
    }
}

#[test]
fn usage_model_ranking_cost_formatting_and_reported_modes() {
    let mut harness = Harness::new(SESSION);
    harness.send(json!({
        "type": "session.usage",
        "total_cost_usd": 0.0461,
        "usage_by_model": {
            "cheap": {"input_tokens": 999, "total_tokens": 999, "total_cost_usd": 0.001},
            "free": {"total_tokens": 10},
            "dear": {"input_tokens": 8303, "output_tokens": 120, "total_tokens": 8423, "total_cost_usd": 0.0451},
        },
    }));
    let usage = harness
        .reducer
        .sections()
        .iter()
        .find(|s| s.id == "usage")
        .unwrap()
        .clone();
    let detail = |id: &str| {
        usage
            .details
            .iter()
            .find(|d| d.id == id)
            .map(|d| d.text.as_str())
    };
    assert_eq!(detail("model_in_use"), Some("dear"));
    assert_eq!(detail("overview_cost"), Some("$0.05"));
    assert_eq!(
        detail("overview_models"),
        Some("dear\t$0.05\ncheap\t<$0.01\nfree\t")
    );
    assert_eq!(detail("overview_tokens"), Some("9432"));

    harness.send(json!({"type": "session.codex_approval_mode", "approval_mode": "approve-for-me"}));
    harness.send(json!({"type": "session.permission_mode", "permission_mode": "acceptEdits"}));
    let approval = harness
        .reducer
        .sections()
        .iter()
        .find(|s| s.id == "approval")
        .unwrap();
    assert_eq!(
        (approval.summary.as_str(), approval.details[0].text.as_str()),
        ("Approve For Me", "approve-for-me")
    );
}

#[test]
fn background_tasks_replacement_lists_and_invalidation_events() {
    let mut harness = Harness::new(SESSION);
    harness.send(json!({"type": "session.status", "status": "waiting",
        "background_task_count": 3, "background_tasks": [
            {"id": "sh_1", "description": "Dev server", "command": "npm run dev"},
            {"command": "  tail -f log  "}]}));
    let bg = harness
        .reducer
        .sections()
        .iter()
        .find(|s| s.id == "background-tasks")
        .unwrap();
    assert_eq!(
        (bg.summary.as_str(), bg.details.len()),
        ("3 background tasks", 3)
    );
    harness.send(json!({"type": "session.status", "status": "idle"}));
    assert_eq!(
        harness.snapshot().event_state.background_task_count,
        Some(3)
    );
    harness.send(json!({"type": "session.status", "status": "failed"}));
    assert_eq!(
        harness.snapshot().event_state.background_tasks,
        Some(Vec::new())
    );

    let lines = events("EventParity--TodosPresenceAndMCPReplacementListsClearOldEntries.jsonl");
    for pair in lines.chunks(2) {
        let mut h = Harness::new(SESSION);
        h.send_all(pair);
        let st = &h.snapshot().event_state;
        assert!(
            st.todos.as_deref() == Some(&[][..])
                || st.viewers.as_deref() == Some(&[][..])
                || st
                    .mcp_startup
                    .as_ref()
                    .is_some_and(std::collections::BTreeMap::is_empty)
        );
    }

    let mut inv = Harness::new(SESSION);
    let inv_lines = events(
        "EventParity--CatalogSkillsAndChangedFilesInvalidateWithoutInventedTranscript.jsonl",
    );
    for line in &inv_lines[..3] {
        assert!(inv.send(line.clone()).effects.reconcile);
    }
    inv.send(inv_lines[3].clone());
    assert_eq!(
        inv.snapshot().event_state.collaboration_mode.as_deref(),
        Some("plan")
    );
    assert_eq!(
        inv.send(inv_lines[4].clone())
            .effects
            .changed_files_environment
            .as_deref(),
        Some("local")
    );
    assert_eq!(
        inv.snapshot()
            .event_state
            .changed_files
            .as_ref()
            .unwrap()
            .get("local"),
        Some(&ChangedFiles::Loading)
    );
    assert_eq!(inv.snapshot().rows, []);
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn startup_sandbox_launch_and_settled_reconciliation_transitions() {
    let mut harness = Harness::new(SESSION);
    let lines =
        events("EventParity--StartupTransitionsRetainFailuresAndClearTransientTerminalState.jsonl");
    harness.send(lines[0].clone());
    assert!(
        harness
            .reducer
            .sections()
            .iter()
            .any(|s| s.id == "terminal-pending")
    );
    harness.send(lines[1].clone());
    assert!(
        !harness
            .reducer
            .sections()
            .iter()
            .any(|s| s.id == "terminal-pending")
    );
    harness.send_all(&lines[2..]);
    assert_eq!(
        harness
            .snapshot()
            .header
            .sandbox_launch
            .as_ref()
            .map(|l| l.stage),
        Some(LaunchStage::Failed)
    );

    let sandbox = |fields: Value| {
        let mut ev = json!({"type": "session.sandbox_status", "conversation_id": SESSION});
        for (k, v) in fields.as_object().unwrap() {
            ev[k] = v.clone();
        }
        ev
    };
    let mut launch = Harness::new(SESSION);
    let first = launch.send(sandbox(
        json!({"stage": "provisioning", "provider": "example"}),
    ));
    assert!(first.effects.reconcile && first.changes.header.is_some());
    launch.send(sandbox(json!({"stage": "failed", "error": "No capacity"})));
    assert!(
        launch
            .send(sandbox(json!({"stage": "brand_new"})))
            .changes
            .is_empty()
    );
    let changes = launch.reducer.set_header(header(SESSION));
    launch.check(&changes);
    assert_eq!(
        launch
            .snapshot()
            .header
            .sandbox_launch
            .as_ref()
            .map(|l| l.stage),
        Some(LaunchStage::Failed)
    );

    let mut settled = conversation(SESSION, Vec::new());
    settled.event_state.sandbox_settled = Some(true);
    launch.reconcile(settled);
    assert_eq!(
        launch
            .snapshot()
            .header
            .sandbox_launch
            .as_ref()
            .map(|l| l.stage),
        Some(LaunchStage::Ready)
    );

    let mut from_read = conversation(SESSION, Vec::new());
    from_read.event_state.sandbox = Some(SandboxStatus {
        stage: SandboxStage::Cloning,
        error: None,
        provider: Some("example".to_owned()),
        details: None,
    });
    assert_eq!(
        Harness::from_snapshot(from_read)
            .snapshot()
            .header
            .sandbox_launch
            .as_ref()
            .map(|l| l.stage),
        Some(LaunchStage::Cloning)
    );
}

#[test]
fn resources_children_and_supersession_merge_and_classify() {
    let mut res = Harness::new(SESSION);
    let res_lines = events("EventParity--ResourcesAreScopedAndDeletedFromActiveState.jsonl");
    res.send_all(&res_lines[..4]);
    assert!(
        res.snapshot()
            .event_state
            .resources
            .as_ref()
            .unwrap()
            .contains_key("terminal-1")
    );
    res.send(res_lines[4].clone());
    assert!(
        !res.snapshot()
            .event_state
            .resources
            .as_ref()
            .unwrap()
            .contains_key("terminal-1")
    );

    let mut child = Harness::new(SESSION);
    let child_lines =
        events("EventParity--ChildUpdatesMergeAndSupersessionKeepsSourceConversation.jsonl");
    child.send_all(&child_lines[..3]);
    let entry = &child.snapshot().event_state.children.as_ref().unwrap()["child-1"];
    assert_eq!(entry.get("title"), Some(&json!("Child task")));
    child.send(json!({
        "type": "session.child_session.updated", "conversation_id": SESSION,
        "child_session_id": "child-1", "child": {"busy": true, "pending_elicitations_count": 1},
    }));
    assert_eq!(
        child
            .reducer
            .sections()
            .iter()
            .find(|s| s.id == "child-child-1")
            .unwrap()
            .summary,
        "Needs you"
    );
    child.send(child_lines[3].clone());
    assert_eq!(
        child.snapshot().event_state.superseded_by.as_deref(),
        Some("replacement-session")
    );

    let settled_lines = events("EventParity--SettledChildrenNeverReadAsStarting.jsonl");
    let mut replayed = Harness::new(SESSION);
    replayed.send_all(&settled_lines);
    let labels: Vec<&str> = replayed
        .reducer
        .sections()
        .iter()
        .filter(|s| s.id.starts_with("child-"))
        .map(|s| s.summary.as_str())
        .collect();
    assert_eq!(labels, ["Idle", "Idle", "Idle"]);
}

#[test]
fn scoping_heartbeats_display_only_unknown_redaction_and_elicitation_isolation() {
    for line in events("EventParity--SessionEventsFromOtherConversationCannotMutateSnapshot.jsonl")
    {
        let mut harness = Harness::new(SESSION);
        let outcome = harness.send(line);
        assert!(!outcome.effects.changed && outcome.changes.is_empty());
    }

    let mut hb = Harness::new(SESSION);
    let hb_lines =
        events("EventParity--TransportHeartbeatsNeverCreateTranscriptOrEndResponse.jsonl");
    hb.send(hb_lines[0].clone());
    for line in &hb_lines[1..] {
        assert!(hb.send(line.clone()).changes.is_empty());
        assert_eq!(hb.snapshot().header.status, TurnStatus::Running);
    }

    let display_lines = events("EventParity--DisplayOnlyEventsHaveMeaningfulTypedActivity.jsonl");
    for (line, (kind, needle)) in display_lines.iter().zip([
        (ActivityKind::File, "fixture.txt"),
        (ActivityKind::Retry, "Fixture retry"),
        (ActivityKind::Error, "Fixture failure"),
        (ActivityKind::ClientTask, "fixture-task"),
        (ActivityKind::Browser, "navigate"),
        (ActivityKind::Policy, "Fixture policy denial"),
    ]) {
        let mut h = Harness::new(SESSION);
        h.send(line.clone());
        let row = h
            .snapshot()
            .rows
            .iter()
            .find(|r| r.activity_kind() == Some(kind))
            .unwrap();
        assert!(display_text(row).contains(needle));
    }

    let mut unknown = Harness::new(SESSION);
    unknown.send(json!({
        "type": "response.future_activity", "id": "future-event", "message": "Useful",
        "payload": {"text": "x ".repeat(20_000), "api_key": "PRIVATE_KEY", "encrypted_content": "PRIVATE_DATA"},
    }));
    let content = display_text(unknown.last());
    assert!(
        content.contains("Useful")
            && content.chars().count() < 50_000
            && !content.contains("PRIVATE_")
    );

    let mut elicit = Harness::new(SESSION);
    let el_lines = events(
        "EventParity--ElicitationResolutionRequiresExactIDAndToolOutputCannotResolveIt.jsonl",
    );
    elicit.send_all(&el_lines[..3]);
    assert_eq!(elicit.pending_ids(), ["approval-1"]);
    elicit.send(el_lines[3].clone());
    assert_eq!(elicit.pending_ids(), Vec::<&str>::new());
}

#[test]
fn compaction_tool_streaming_reasoning_interleave_and_nested_interruption() {
    for (name, expected_tokens) in [
        (
            "EventParity--CompactionCompletesOrFailsWithoutChangingTranscriptMeaning--completed.jsonl",
            Some(84),
        ),
        (
            "EventParity--CompactionCompletesOrFailsWithoutChangingTranscriptMeaning--failed.jsonl",
            None,
        ),
    ] {
        let mut h = Harness::with_rows(SESSION, vec![user("before", "Question")]);
        let lines = events(name);
        h.send(lines[0].clone());
        assert!(
            h.snapshot()
                .rows
                .iter()
                .any(|r| r.activity_kind() == Some(ActivityKind::Compaction) && r.is_streaming)
        );
        h.send(lines[1].clone());
        assert_eq!(h.snapshot().event_state.context_tokens, expected_tokens);
        assert!(
            h.snapshot()
                .rows
                .iter()
                .any(|r| r.role == RowRole::User && r.text == "Question")
        );
    }

    let mut tool = Harness::new(SESSION);
    tool.send_all(&events("EventParity--ToolOutputStreamsThenFinalCommitReplacesPreviewAndReplayDoesNotDuplicate.jsonl"));
    let results: Vec<_> = tool
        .snapshot()
        .rows
        .iter()
        .filter(|r| r.activity_kind() == Some(ActivityKind::ToolResult))
        .collect();
    assert_eq!(results.len(), 1);
    assert!(
        display_text(results[0]).contains("Partial output completed") && !results[0].is_streaming
    );

    let mut reasoning = Harness::new(SESSION);
    reasoning.send_all(&events("EventParity--ReasoningSummaryInterleavesWithTextAndCommitRetiresOnlyMatchingActivity.jsonl"));
    assert_eq!(
        reasoning.assistant_texts(),
        ["Before reasoning", "After reasoning"]
    );
    assert!(!reasoning.all_display().contains("PRIVATE_RAW_REASONING"));

    let mut nested = Harness::new(SESSION);
    nested.send_all(&events(
        "EventParity--NestedInterruptionSealsOnlyTheMatchingLiveTurn.jsonl",
    ));
    assert_eq!(nested.snapshot().header.status, TurnStatus::Idle);
    assert_eq!(nested.assistant_texts(), ["Partial reply"]);
    assert!(!nested.snapshot().rows.iter().any(|r| r.is_streaming));
}
