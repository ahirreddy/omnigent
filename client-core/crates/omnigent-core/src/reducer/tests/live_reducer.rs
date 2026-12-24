//! Live conversation reducer state machine tests: streaming, hydration reconciliation,
//! response lifecycle, decisions, configuration, goals, and safety caps.

use std::collections::BTreeMap;

use omnigent_protocol::events::{Todo, TodoStatus};
use omnigent_protocol::sessions::{NativeModelOption, SessionListItem, SessionSnapshot};
use omnigent_protocol::{ConversationItem, FromWire, ServerStreamEvent};
use serde_json::{Value, json};

use super::{Harness, assistant, conversation, events, user};
use crate::reducer::live::matches_text;
use crate::reducer::state::update_record;
use crate::reducer::{
    ChangedFiles, MAX_RECORDS, ReducerError, ReportedValue, RowRole, SessionEventState,
    SessionSettings, TurnStatus, canonical_event_type, effort_label, model_label, project_item,
    sections,
};

const SESSION: &str = "session1";

fn reducer_events(name: &str) -> Vec<Value> {
    events(&format!("LiveConversationReducer--{name}.jsonl"))
}

#[test]
fn native_wrapper_completion_and_interruption_streaming_lifecycle() {
    let mut consecutive = Harness::new(SESSION);
    let lines = reducer_events("NativeRepliesStreamAfterWrapperCompletionAcrossConsecutiveTurns");
    for (turn, chunk) in lines.chunks(7).enumerate() {
        let turn = turn + 1;
        consecutive.send_all(&chunk[..4]);
        assert!(consecutive.last().is_streaming);
        consecutive.send_all(&chunk[4..]);
        assert_eq!(consecutive.last().id, format!("saved{turn}"));
    }

    let mut unsealed = Harness::new(SESSION);
    unsealed.send_all(&reducer_events(
        "WrapperCompletionDoesNotSealNativeTextAlreadyStreaming",
    ));
    assert_eq!(unsealed.ids(), ["saved"]);

    let mut interrupted = Harness::new(SESSION);
    let int_lines = reducer_events("NativeInterruptionRejectsLateTextButNextTurnStillStreams");
    interrupted.send_all(&int_lines[..4]);
    assert!(interrupted.last().interrupted && !interrupted.last().is_streaming);
    interrupted.send_all(&int_lines[4..]);
    assert_eq!(interrupted.texts(), ["Partial", "Next reply"]);

    for (harness_name, reported, expected) in [
        ("codex-native", true, TurnStatus::Running),
        ("codex-native", false, TurnStatus::Idle),
        ("openai-agents", true, TurnStatus::Idle),
    ] {
        let mut snap = conversation(SESSION, Vec::new());
        snap.header.settings = Some(SessionSettings {
            harness: Some(harness_name.to_owned()),
            ..SessionSettings::default()
        });
        let mut h = Harness::from_snapshot(snap);
        if reported {
            h.send(
                json!({"type": "session.status", "conversation_id": SESSION, "status": "running"}),
            );
        }
        h.send(json!({"type": "response.in_progress", "response": {"id": "resp_wrapper"}}));
        h.send(json!({"type": "response.completed", "response": {"id": "resp_wrapper"}}));
        assert_eq!(h.snapshot().header.status, expected);
    }
}

#[test]
fn delta_dedup_commit_retirement_and_post_completion_blocking() {
    let mut dedup = Harness::new(SESSION);
    dedup.send_all(&reducer_events(
        "NativeDeltasDeduplicateIndexAndCommitRetiresPreview",
    ));
    assert_eq!(dedup.ids(), ["persisted1"]);

    let mut dup_commit = Harness::with_rows(SESSION, vec![assistant("old", "Old reply")]);
    dup_commit.send_all(&reducer_events(
        "DuplicateCommittedItemCannotDiscardNewerPreview",
    ));
    assert_eq!(dup_commit.last().text, "New streaming reply continues");

    let mut segments = Harness::new(SESSION);
    segments.send_all(&reducer_events(
        "OrdinaryDeltaSegmentsBecomePersistedItemsWithoutDuplicates",
    ));
    assert_eq!(segments.ids(), ["item1", "item2"]);

    let mut blocked = Harness::new(SESSION);
    let bl = reducer_events("OrdinaryResponseDeltasRemainBlockedAfterCompletion");
    blocked.send_all(&bl[..3]);
    assert!(blocked.send(bl[3].clone()).changes.is_empty());

    let mut final_split = Harness::new(SESSION);
    final_split.send(json!({"type": "response.in_progress", "response_id": "r1"}));
    final_split
        .send(json!({"type": "response.output_text.delta", "delta": "first", "final": true}));
    final_split.send(json!({"type": "response.output_text.delta", "delta": "second"}));
    assert_eq!(final_split.texts(), ["first", "second"]);

    // Late tool output cannot resurrect a saved result.
    let mut late_tool = Harness::new(SESSION);
    late_tool.send(json!({"type": "response.in_progress", "response_id": "r1"}));
    late_tool.send(json!({
        "type": "response.output_item.done", "response_id": "r1",
        "item": {"id": "out1", "type": "function_call_output", "call_id": "c1", "output": "done", "response_id": "r1"},
    }));
    assert!(
        late_tool
            .send(json!({"type": "response.function_call_output.delta", "call_id": "c1", "delta": "late"}))
            .changes
            .is_empty()
    );
}

#[test]
fn hydration_reconciliation_preserves_previews_order_and_retires_commits() {
    let mut in_place = Harness::new(SESSION);
    let ip = reducer_events("InPlaceHydrationPreservesPrefixAndNativeChunkDeduplication");
    in_place.send(ip[0].clone());
    let mut meta = conversation(SESSION, Vec::new());
    meta.header.title = "Renamed".to_owned();
    in_place.reconcile(meta);
    in_place.send_all(&ip[1..]);
    assert_eq!(in_place.texts(), ["Hello world"]);

    let mut prefix = Harness::new(SESSION);
    let pf = reducer_events("OlderHistoryPrefixCannotRetireNewerStreamingText");
    prefix.send(pf[0].clone());
    prefix.reconcile(conversation(SESSION, vec![assistant("saved", "Hello")]));
    assert!(prefix.last().is_streaming);
    prefix.send_all(&pf[1..]);
    assert_eq!(prefix.ids(), ["saved"]);

    let question = user("user", "Question");
    let mut positioned = Harness::with_rows(SESSION, vec![question.clone()]);
    let pos = reducer_events("InPlaceHydrationPreservesOrdinaryResponsePrefixAndPreviewPosition");
    positioned.send_all(&pos[..3]);
    let tool = positioned.last().clone();
    positioned.reconcile(conversation(SESSION, vec![question, tool]));
    positioned.send(pos[3].clone());
    assert_eq!(
        positioned.ids(),
        ["user", "live:response:response1:0", "tool"]
    );

    let mut commit_first = Harness::new(SESSION);
    let cf = reducer_events("HydrationCommitRetiresMatchingPreviewBeforeBufferedFinalItem");
    commit_first.send(cf[0].clone());
    commit_first.reconcile(conversation(
        SESSION,
        vec![assistant("persisted", "Hello world")],
    ));
    commit_first.send_all(&cf[1..]);
    assert_eq!(commit_first.ids(), ["persisted"]);
}

#[test]
fn response_queuing_adoption_stale_completion_and_pending_decision_precedence() {
    let mut h = Harness::new(SESSION);
    h.send(json!({"type": "response.in_progress"}));
    h.send(json!({"type": "response.output_text.delta", "delta": "early"}));
    h.send(json!({"type": "response.in_progress", "response_id": "r1"}));
    assert_eq!(h.last().response_id.as_deref(), Some("r1"));
    assert!(
        h.send(json!({"type": "response.queued", "response_id": "r2"}))
            .changes
            .is_empty()
    );
    h.send(json!({"type": "session.status", "status": "running", "response_id": "r2"}));
    assert_eq!(h.reducer.response_id(), Some("r2"));
    assert!(
        h.send(json!({"type": "response.output_text.delta", "delta": "late", "response_id": "r1"}))
            .changes
            .is_empty()
    );

    let mut stale = Harness::new(SESSION);
    let st = reducer_events("StaleResponseCompletionCannotStopNewerReply");
    stale.send(st[0].clone());
    assert!(!stale.send(st[1].clone()).effects.changed);
    assert_eq!(stale.snapshot().header.status, TurnStatus::Running);

    let mut dec = Harness::new(SESSION);
    for id in ["ask1", "ask2"] {
        dec.send(json!({"type": "response.elicitation_request", "elicitation_id": id, "params": {"message": "Approve?"}}));
    }
    dec.send(json!({"type": "session.status", "status": "idle"}));
    assert_eq!(dec.snapshot().header.status, TurnStatus::NeedsResponse);
    dec.send(json!({"type": "response.elicitation_resolved", "elicitation_id": "ask1"}));
    assert_eq!(dec.snapshot().header.status, TurnStatus::NeedsResponse);
    dec.send(json!({"type": "response.elicitation_resolved", "elicitation_id": "ask2"}));
    assert_ne!(dec.snapshot().header.status, TurnStatus::NeedsResponse);
}

#[test]
fn reasoning_compaction_and_preview_matching_boundaries() {
    let mut h = Harness::new(SESSION);
    h.send(json!({"type": "response.in_progress", "response_id": "r1"}));
    h.send(json!({"type": "response.reasoning.started", "item_id": "x"}));
    h.send(json!({"type": "response.reasoning_summary_text.delta", "delta": "thinking", "item_id": "x"}));
    h.send(json!({"type": "response.reasoning.started", "item_id": "x"}));
    let r_id = h.last().id.clone();
    h.send(json!({"type": "response.output_text.delta", "delta": "answer"}));
    assert!(!h.snapshot().row(&r_id).unwrap().is_streaming);

    let compaction = json!({"type": "response.output_item.done", "item": {"id": "c1", "type": "compaction", "summary": "Shorter"}});
    let mut ok = Harness::new(SESSION);
    ok.send(json!({"type": "response.compaction.in_progress"}));
    ok.send(compaction.clone());
    assert_eq!(ok.ids(), ["c1"]);
    let mut fail = Harness::new(SESSION);
    fail.send(json!({"type": "response.compaction.failed"}));
    fail.send(compaction);
    assert_eq!(fail.ids().len(), 2);

    let reasoning_item = |summary: &str, response: &str| {
        let item = ConversationItem::from_value(json!({
            "id": "r", "type": "reasoning", "response_id": response,
            "summary": [{"type": "summary_text", "text": summary}]
        }))
        .unwrap();
        project_item(&item).unwrap().unwrap()
    };
    let mut m = Harness::new(SESSION);
    m.send(json!({"type": "response.in_progress", "response_id": "r1"}));
    m.send(json!({"type": "response.reasoning_summary_text.delta", "delta": "thinking long"}));
    let preview = m.last().clone();
    assert!(
        m.reducer
            .matches_activity(&preview, &reasoning_item("thinking", "r1"))
    );
    assert!(
        !m.reducer
            .matches_activity(&preview, &reasoning_item("thinking long", "r2"))
    );

    let mut tp = assistant("live:m", "Hello");
    tp.response_id = Some("r1".to_owned());
    let mut committed = assistant("c", "Hello there");
    committed.response_id = Some("r1".to_owned());
    assert!(matches_text(&tp, &committed));
    committed.response_id = Some("r2".to_owned());
    assert!(!matches_text(&tp, &committed));
}

#[test]
fn configuration_catalog_and_goal_ordering_respect_scope() {
    let mut snap = conversation(SESSION, Vec::new());
    snap.header.settings = Some(SessionSettings {
        harness: Some("codex-native".to_owned()),
        model_override: ReportedValue::Value {
            value: "sample-balanced".to_owned(),
        },
        reasoning_effort: ReportedValue::HarnessDefault,
        model_options: vec![
            serde_json::from_value::<NativeModelOption>(
                json!({"id": "sample-balanced", "displayName": "Sample Balanced"}),
            )
            .unwrap(),
        ],
        ..SessionSettings::default()
    });
    let mut h = Harness::from_snapshot(snap);
    let lines =
        reducer_events("ConfigurationEventsRetainUnknownValuesAndDistinguishNullFromMissing");
    assert!(h.try_send(lines[1].clone()).is_err());
    assert!(h.send(lines[3].clone()).effects.reconcile);
    assert_eq!(
        model_label(h.snapshot().header.settings.as_ref().unwrap()),
        "unknown-raw-model"
    );
    h.send(lines[4].clone());
    assert_eq!(
        effort_label(h.snapshot().header.settings.as_ref().unwrap()),
        "High"
    );
    h.send(lines[5].clone());
    assert_eq!(
        effort_label(h.snapshot().header.settings.as_ref().unwrap()),
        "Harness default"
    );
    assert!(
        h.send(json!({"type": "session.model_options"}))
            .effects
            .reconcile
    );

    let mut goals = Harness::new(SESSION);
    let active = json!({"objective": "Ship a fix", "status": "active"});
    goals.send(json!({"type": "session.goal.updated", "conversation_id": SESSION, "source": "codex-native", "reported_at": 10, "goal": active}));
    goals.send(json!({"type": "session.goal.updated", "conversation_id": SESSION, "source": "codex-native", "reported_at": 11, "goal": null}));
    assert!(goals.send(json!({"type": "session.goal.updated", "conversation_id": SESSION, "source": "codex-native", "reported_at": 10, "goal": active})).changes.is_empty());
    let row = json!({"id": SESSION, "status": "idle", "created_at": 1, "native_goal": {"source": "codex-native", "reported_at": 10, "goal": active}});
    let listed: SessionListItem = serde_json::from_value(row.clone()).unwrap();
    assert!(
        crate::sessions::saved_summaries(&[listed]).unwrap()[0]
            .goal_observation
            .is_some()
    );
    let stale: SessionSnapshot = serde_json::from_value(row).unwrap();
    let cleared = &goals.snapshot().header;
    assert_eq!(
        crate::reconcile::header_from_snapshot(&stale, Some(cleared))
            .unwrap()
            .goal_observation,
        cleared.goal_observation
    );
}

#[test]
fn consumed_input_hidden_context_provider_failure_and_persisted_error() {
    let mut consumed = Harness::new(SESSION);
    let cl = reducer_events("ConsumedInputKeepsStableIDAndPendingCorrelation");
    let first = consumed.send(cl[0].clone());
    consumed.send(cl[1].clone());
    assert_eq!(
        (
            first.effects.consumed_item_id.as_deref(),
            first.effects.consumed_pending_id.as_deref()
        ),
        (Some("user1"), Some("pending1"))
    );
    assert_eq!(consumed.ids(), ["user1"]);

    let mut hidden = Harness::new(SESSION);
    hidden.send_all(&reducer_events("HiddenContextNeverAppearsFromStream"));
    assert_eq!(hidden.snapshot().rows, []);

    let mut failed = Harness::new(SESSION);
    let fl = reducer_events("ProviderFailureEndsSpinnerAndRetainsReadableError");
    failed.send_all(&fl[..2]);
    let out = failed.send(fl[2].clone());
    assert_eq!(out.effects.error.as_deref(), Some("Sign in again"));
    assert_eq!(failed.snapshot().header.status, TurnStatus::Idle);

    let mut err_item = Harness::new(SESSION);
    err_item.send_all(&reducer_events(
        "PersistedErrorItemRetainsCauseWhenReplayedAndDoesNotDuplicate",
    ));
    assert_eq!(err_item.ids(), ["error_1"]);
    assert_eq!(err_item.last().role, RowRole::Tool);
}

#[test]
fn scoping_hollow_malformed_payloads_and_safety_caps() {
    let mut h = Harness::new(SESSION);
    for hollow in [
        json!({"type": "session.sandbox_status", "stage": "brand_new_stage"}),
        json!({"type": "session.superseded", "target_conversation_id": ""}),
        json!({"type": "response.output_file.done", "file_id": ""}),
        json!({"type": "session.title", "conversation_id": "other", "title": "x"}),
    ] {
        assert!(h.send(hollow).changes.is_empty());
    }
    for typed_other in [
        json!({"type": "turn.started", "session_id": "other"}),
        json!({"type": "session.btw_sidechat", "conversation_id": "other", "question": "q", "answer": "a"}),
        json!({"type": "future.event", "session_id": "other"}),
    ] {
        let ev = ServerStreamEvent::from_value(typed_other).unwrap();
        assert!(h.reducer.apply(&ev).unwrap().changes.is_empty());
    }
    for bad in [
        json!(7),
        json!({"type": ""}),
        json!({"type": "session.input.consumed", "data": {"item_id": "i1", "type": "function_call", "data": {"name": 7}}}),
        json!({"type": "response.output_item.done", "item": {"id": "m1", "type": "message", "data": {"role": "narrator", "content": []}}}),
    ] {
        assert!(matches!(
            h.try_send(bad),
            Err(ReducerError::Decode(_) | ReducerError::Projection(_))
        ));
    }
    assert_eq!(
        canonical_event_type("response.TaskStatus.COMPLETED"),
        "response.completed"
    );

    // Sidechat, unknown event cap, record cap, and state sections.
    h.send(json!({"type": "session.btw_sidechat", "question": "why?", "answer": "because", "truncated": true}));
    assert_eq!(h.snapshot().rows, []);
    assert!(
        h.snapshot()
            .event_state
            .quick_answer
            .as_ref()
            .unwrap()
            .truncated
    );
    for index in 0..90 {
        h.send(json!({"type": "future.event", "id": format!("event{index}")}));
    }
    assert_eq!(h.snapshot().rows.len(), 80);

    let mut records: Option<BTreeMap<String, u32>> = None;
    update_record(&mut records, "", Some(1));
    for index in 0..=MAX_RECORDS {
        update_record(&mut records, &format!("{index:08}"), Some(1));
    }
    assert_eq!(records.unwrap().len(), MAX_RECORDS);

    let state = SessionEventState {
        todos: Some(vec![Todo {
            key: "t1".into(),
            content: "Ship".into(),
            status: TodoStatus::InProgress,
            active_form: None,
        }]),
        changed_files: Some(BTreeMap::from([(
            "default".into(),
            ChangedFiles::Failed {
                message: "unavailable".into(),
            },
        )])),
        ..SessionEventState::default()
    };
    let rendered = format!("{:?}", sections(&state));
    assert!(rendered.contains("Ship") && rendered.contains("unavailable"));
}
