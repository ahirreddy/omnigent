//! Live event reconciliation invariant tests (`LiveEventReconciliation--*.jsonl`).

use super::{Harness, assistant, conversation, events, user};
use crate::reducer::{
    Activity, ActivityKind, DetailSection, ReducerError, Row, RowRole, TurnStatus,
};

const SESSION: &str = "session";

fn reconciliation_events(name: &str) -> Vec<serde_json::Value> {
    events(&format!("LiveEventReconciliation--{name}.jsonl"))
}

#[test]
fn stopped_partial_text_and_file_keep_chronology_and_idle_seals_activity() {
    let question = user("user", "Question");
    let mut harness = Harness::with_rows(SESSION, vec![question.clone()]);
    harness.send_all(&reconciliation_events(
        "StoppedPartialTextAndFileKeepTheirChronologyAcrossHydration",
    ));
    let file = harness
        .snapshot()
        .rows
        .iter()
        .find(|row| row.activity_kind() == Some(ActivityKind::File))
        .cloned()
        .expect("file row");
    let newer = user("newer", "Next question");
    harness.reconcile(conversation(SESSION, vec![question.clone(), newer.clone()]));
    assert_eq!(
        harness.ids(),
        ["user", "live:response:r1:0", file.id.as_str(), "newer"]
    );
    assert!(!harness.snapshot().rows.iter().any(|row| row.is_streaming));
    let mut fin = assistant("final", "Partial answer");
    fin.response_id = Some("r1".to_owned());
    harness.reconcile(conversation(SESSION, vec![question, fin, newer]));
    assert_eq!(harness.ids(), ["user", "final", file.id.as_str(), "newer"]);

    let mut idle_harness = Harness::new(SESSION);
    let lines =
        reconciliation_events("SessionIdleSealsAllActivityAndLateDeltasCannotRestartSpinner");
    idle_harness.send_all(&lines[..5]);
    let rows = idle_harness.snapshot().rows.clone();
    idle_harness.send_all(&lines[5..]);
    assert_eq!(idle_harness.snapshot().rows, rows);
    assert!(!rows.iter().any(|row| row.is_streaming));
    assert_eq!(idle_harness.snapshot().header.status, TurnStatus::Idle);
}

#[test]
fn native_final_seals_preview_rejects_fractional_and_keeps_unindexed_deltas() {
    let mut harness = Harness::new(SESSION);
    let lines = reconciliation_events("NativeFinalSealsPreviewAndRejectsLateOrFractionalIndices");
    harness.send(lines[0].clone());
    assert!(matches!(
        harness.try_send(lines[1].clone()),
        Err(ReducerError::Decode(_))
    ));
    harness.send_all(&lines[2..]);
    assert_eq!(harness.texts(), ["Hello world"]);
    assert!(!harness.snapshot().rows[0].is_streaming);
    harness.reconcile(conversation(SESSION, Vec::new()));
    assert_eq!(harness.texts(), ["Hello world"]);

    let mut unindexed = Harness::new(SESSION);
    unindexed.send_all(&reconciliation_events(
        "NativeMessagesWithoutOptionalIndicesKeepEveryDelta",
    ));
    assert_eq!(unindexed.texts(), ["Hello world"]);
}

#[test]
fn old_response_and_repeated_tool_call_ids_stay_response_scoped() {
    let mut harness = Harness::new(SESSION);
    let lines = reconciliation_events("OldResponseStartStatusAndDeltasCannotInterruptNewResponse");
    harness.send_all(&lines[..4]);
    let current = harness.snapshot().clone();
    for stale in &lines[4..9] {
        harness.send(stale.clone());
        assert_eq!(*harness.snapshot(), current);
    }
    harness.send_all(&lines[9..]);
    assert_eq!(harness.ids(), ["old-final", "live:response:new:0"]);
    assert!(harness.last().is_streaming);

    let mut calls = Harness::new(SESSION);
    let call_lines = reconciliation_events(
        "RepeatedToolCallIDsRemainResponseScopedAndOldCommitDoesNotConsumeNewPreview",
    );
    calls.send_all(&call_lines[..6]);
    assert_eq!(calls.last().response_id.as_deref(), Some("r2"));
    calls.send_all(&call_lines[6..]);
    assert_eq!(calls.ids(), ["old-result", "new-result"]);
}

#[test]
fn reasoning_commit_error_replay_and_incomplete_reason_reconcile_cleanly() {
    let mut reasoning = Harness::new(SESSION);
    let lines =
        reconciliation_events("ReasoningCommitReplayAndHydrationRetireOnlyCorrespondingSummary");
    let (before, last) = lines.split_at(lines.len() - 1);
    reasoning.send_all(before);
    let first = reasoning.snapshot().rows[0].clone();
    let mut summary2 = Row::text("summary2", RowRole::Tool, "Summary");
    summary2.response_id = Some("r1".to_owned());
    summary2.activity = Some(Activity {
        kind: ActivityKind::Reasoning,
        title: "Reasoning summary".to_owned(),
        summary: "Second summary".to_owned(),
        status: None,
        details: vec![DetailSection::new(
            "summary",
            "Summary",
            "Second summary",
            false,
        )],
    });
    reasoning.reconcile(conversation(SESSION, vec![first, summary2]));
    reasoning.send_all(last);
    assert_eq!(reasoning.ids(), ["summary1", "summary2"]);

    let mut err_harness = Harness::new(SESSION);
    err_harness.send_all(&reconciliation_events(
        "ErrorLiveStatusStoredAndReplayBecomeOneReadableRow",
    ));
    assert_eq!(err_harness.ids(), ["error1"]);
    assert_eq!(
        err_harness.snapshot().header.failure_message.as_deref(),
        Some("Visible failure")
    );

    let mut incomplete = Harness::new(SESSION);
    incomplete.send_all(&reconciliation_events(
        "IncompleteReasonIsVisibleAfterResponseStops",
    ));
    assert_eq!(incomplete.snapshot().header.status, TurnStatus::Idle);
    assert_eq!(
        incomplete.snapshot().header.failure_message.as_deref(),
        Some("max_output_tokens")
    );
}

#[test]
fn invalid_status_secret_redaction_and_elicitation_replay_guards() {
    let mut status_harness = Harness::new(SESSION);
    let status_lines = reconciliation_events("InvalidSessionStatusDoesNotPoisonMetadata");
    status_harness.send(status_lines[0].clone());
    let before = status_harness.snapshot().clone();
    assert!(
        status_harness
            .send(status_lines[1].clone())
            .changes
            .is_empty()
    );
    assert_eq!(*status_harness.snapshot(), before);

    let mut secret_harness = Harness::new(SESSION);
    let secret_lines =
        reconciliation_events("StreamingStructuredToolOutputDoesNotLeakPartialSecrets");
    let detail = |harness: &Harness| {
        harness
            .snapshot()
            .rows
            .first()
            .and_then(|row| row.activity.as_ref())
            .and_then(|activity| activity.details.first())
            .map(|detail| detail.text.clone())
            .unwrap_or_default()
    };
    secret_harness.send(secret_lines[0].clone());
    assert!(!detail(&secret_harness).contains("PRIVATE"));
    secret_harness.send(secret_lines[1].clone());
    assert!(detail(&secret_harness).contains("Visible"));
    assert!(!detail(&secret_harness).contains("PRIVATE"));

    let mut elicit = Harness::new(SESSION);
    let elicit_lines = reconciliation_events(
        "ResolvedElicitationReplayCannotReappearAndUnknownResolutionDoesNotStopResponse",
    );
    elicit.send_all(&elicit_lines[..2]);
    assert_eq!(elicit.snapshot().header.status, TurnStatus::Running);
    elicit.send(elicit_lines[2].clone());
    let stale = elicit.snapshot().clone();
    elicit.send_all(&elicit_lines[3..]);
    elicit.reconcile(stale);
    assert_eq!(elicit.pending_ids(), Vec::<&str>::new());
    assert_eq!(elicit.snapshot().header.status, TurnStatus::Running);
}
