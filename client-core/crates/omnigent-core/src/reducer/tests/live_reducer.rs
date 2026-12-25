//! Live conversation reducer state machine, reconciliation invariants, row-op properties,
//! and safety-cap tests.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::{Harness, assistant, conversation, events, item_row, parse_json, user};
use crate::reducer::state::update_record;
use crate::reducer::{
    ActivityKind, ChangeSet, MAX_RECORDS, ReducerError, Row, RowOp, RowOpError, RowRole,
    TurnStatus, apply_row_ops, diff_rows, effort_label, model_label,
};
use crate::testing::{asserts, chk, eqs, for_cases};
use omnigent_protocol::sessions::{SessionListItem, SessionSnapshot};
use omnigent_protocol::{FromWire, ServerStreamEvent};
use proptest::prelude::*;
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
const SESSION: &str = "session1";
const REC_SESSION: &str = "session";
fn lr(name: &str) -> Vec<Value> {
    events(&format!("LiveConversationReducer--{name}.jsonl"))
}
fn replay(name: &str) -> Harness {
    Harness::replay(SESSION, &format!("LiveConversationReducer--{name}.jsonl"))
}
fn rec(name: &str) -> Vec<Value> {
    events(&format!("LiveEventReconciliation--{name}.jsonl"))
}
fn rec_replay(name: &str) -> Harness {
    let mut h = Harness::new(REC_SESSION);
    h.send_all(&rec(name));
    h
}

#[test]
fn native_wrapper_completion_interruption_and_dedup_fixtures() {
    let mut consecutive = Harness::new(SESSION);
    for (turn, chunk) in lr("NativeRepliesStreamAfterWrapperCompletionAcrossConsecutiveTurns")
        .chunks(7)
        .enumerate()
    {
        consecutive.send_all(&chunk[..4]);
        assert!(consecutive.last().is_streaming);
        consecutive.send_all(&chunk[4..]);
        assert_eq!(consecutive.last().id, format!("saved{}", turn + 1));
    }
    let mut intr = Harness::new(SESSION);
    let il = lr("NativeInterruptionRejectsLateTextButNextTurnStillStreams");
    intr.send_all(&il[..4]);
    let (was_intr, was_stream) = (intr.last().interrupted, intr.last().is_streaming);
    intr.send_all(&il[4..]);
    for_cases! { (name, want) in {
        ("WrapperCompletionDoesNotSealNativeTextAlreadyStreaming", "saved");
        ("NativeDeltasDeduplicateIndexAndCommitRetiresPreview", "persisted1");
        ("OrdinaryDeltaSegmentsBecomePersistedItemsWithoutDuplicates", "item1,item2");
        ("HiddenContextNeverAppearsFromStream", "");
    } { assert_eq!(replay(name).ids().join(","), want, "{name}"); }}
    let mut dup = Harness::with_rows(SESSION, vec![assistant("old", "Old reply")]);
    dup.send_all(&lr("DuplicateCommittedItemCannotDiscardNewerPreview"));
    let mut blocked = Harness::new(SESSION);
    let bl = lr("OrdinaryResponseDeltasRemainBlockedAfterCompletion");
    blocked.send_all(&bl[..3]);
    let mut stale = Harness::new(SESSION);
    let st = lr("StaleResponseCompletionCannotStopNewerReply");
    stale.send_at(&st, 0);
    asserts! { was_intr; !was_stream; !stale.send_at(&st, 1).effects.changed; }
    eqs! {
        (intr.texts(), dup.last().text.as_str()) => (vec!["Partial", "Next reply"], "New streaming reply continues");
        (blocked.send_at(&bl, 3).changes, stale.status()) => (ChangeSet::default(), TurnStatus::Running);
    }
}

#[test]
fn hydration_reconciliation_config_and_consumed_input_fixtures() {
    let snap = |rs| conversation(SESSION, rs);
    let run = |name, auth| {
        let mut h = Harness::new(SESSION);
        let xs = lr(name);
        h.send_at(&xs, 0);
        h.reconcile(auth);
        (h, xs)
    };
    let mut meta = snap(Vec::new());
    meta.header.title = "Renamed".into();
    let (mut h1, xs1) = run(
        "InPlaceHydrationPreservesPrefixAndNativeChunkDeduplication",
        meta,
    );
    h1.send_all(&xs1[1..]);
    let (mut h2, xs2) = run(
        "OlderHistoryPrefixCannotRetireNewerStreamingText",
        snap(vec![assistant("saved", "Hello")]),
    );
    let h2_stream = h2.last().is_streaming;
    h2.send_all(&xs2[1..]);
    let (mut h3, xs3) = run(
        "HydrationCommitRetiresMatchingPreviewBeforeBufferedFinalItem",
        snap(vec![assistant("persisted", "Hello world")]),
    );
    h3.send_all(&xs3[1..]);
    let q = user("user", "Question");
    let mut pos_h = Harness::with_rows(SESSION, vec![q.clone()]);
    let pos = lr("InPlaceHydrationPreservesOrdinaryResponsePrefixAndPreviewPosition");
    pos_h.send_all(&pos[..3]);
    let tool = pos_h.last().clone();
    pos_h.reconcile(snap(vec![q, tool]));
    pos_h.send_at(&pos, 3);
    let mut c = Harness::new(SESSION);
    let cl = lr("ConsumedInputKeepsStableIDAndPendingCorrelation");
    let first = c.send_at(&cl, 0);
    c.send_at(&cl, 1);
    let mut failed = Harness::new(SESSION);
    let fl = lr("ProviderFailureEndsSpinnerAndRetainsReadableError");
    failed.send_all(&fl[..2]);
    let err_msg = failed.send_at(&fl, 2).effects.error;
    let err = replay("PersistedErrorItemRetainsCauseWhenReplayedAndDoesNotDuplicate");
    assert!(h2_stream);
    eqs! {
        (h1.texts(), h2.ids(), h3.ids()) => (vec!["Hello world"], vec!["saved"], vec!["persisted"]);
        (pos_h.ids(), c.ids()) => (vec!["user", "live:response:response1:0", "tool"], vec!["user1"]);
        (first.effects.consumed_item_id.as_deref(), first.effects.consumed_pending_id.as_deref()) => (Some("user1"), Some("pending1"));
        (err_msg.as_deref(), failed.status(), err.ids(), err.last().role) => (Some("Sign in again"), TurnStatus::Idle, vec!["error_1"], RowRole::Tool);
    }
}

#[test]
fn config_goals_decisions_scoping_and_caps() {
    let base: SessionSnapshot = serde_json::from_str(r#"{"id":"session1","status":"idle","created_at":1,"harness":"codex-native","model_override":"sample-balanced","reasoning_effort":null,"model_options":[{"id":"sample-balanced","displayName":"Sample Balanced"}]}"#).unwrap();
    let mut snap = conversation(SESSION, Vec::new());
    snap.header = crate::reconcile::header_from_snapshot(&base, None).unwrap();
    let mut h = Harness::from_snapshot(snap);
    let lines = lr("ConfigurationEventsRetainUnknownValuesAndDistinguishNullFromMissing");
    asserts! { h.try_send(lines[1].clone()).is_err(); h.send_at(&lines, 3).effects.reconcile; }
    let m1 = model_label(h.snapshot().header.settings.as_ref().unwrap());
    h.send_at(&lines, 4);
    let e1 = effort_label(h.snapshot().header.settings.as_ref().unwrap());
    h.send_at(&lines, 5);
    let e2 = effort_label(h.snapshot().header.settings.as_ref().unwrap());
    let mut goals = Harness::new(SESSION);
    let active = r#"{"type":"session.goal.updated","conversation_id":"session1","source":"codex-native","reported_at":10,"goal":{"objective":"Ship","status":"active"}}"#;
    goals.send_str(active);
    goals.send_str(r#"{"type":"session.goal.updated","conversation_id":"session1","source":"codex-native","reported_at":11,"goal":null}"#);
    let listed: SessionListItem = serde_json::from_str(r#"{"id":"session1","status":"idle","created_at":1,"native_goal":{"source":"codex-native","reported_at":10,"goal":{"objective":"Ship","status":"active"}}}"#).unwrap();
    let mut dec = Harness::new(SESSION);
    dec.send_str(r#"{"type":"response.elicitation_request","elicitation_id":"ask1","params":{"message":"Ok?"}}"#);
    dec.send_str(r#"{"type":"session.status","status":"idle"}"#);
    let st1 = dec.status();
    dec.send_str(r#"{"type":"response.elicitation_resolved","elicitation_id":"ask1"}"#);
    let ev = ServerStreamEvent::from_value(parse_json(
        r#"{"type":"turn.started","session_id":"other"}"#,
    ))
    .unwrap();
    let other_ch = dec.reducer.apply(&ev).unwrap().changes;
    let bad_ev = dec.try_send(parse_json(r#"{"type":""}"#));
    for i in 0..90 {
        dec.send_str(&format!(r#"{{"type":"future.event","id":"event{i}"}}"#));
    }
    let mut records: Option<BTreeMap<String, u32>> = None;
    for i in 0..=MAX_RECORDS {
        update_record(&mut records, &format!("{i:08}"), Some(1));
    }
    asserts! { goals.is_noop(active); crate::sessions::saved_summaries(&[listed]).unwrap()[0].goal_observation.is_some(); dec.status() != TurnStatus::NeedsResponse; }
    chk! { bad_ev => Err(ReducerError::Decode(_)); }
    eqs! {
        (m1.as_str(), e1.as_str(), e2.as_str()) => ("unknown-raw-model", "High", "Harness default");
        (st1, other_ch, dec.rows().len(), records.unwrap().len()) => (TurnStatus::NeedsResponse, ChangeSet::default(), 80, MAX_RECORDS);
    }
}

#[test]
fn live_event_reconciliation_fixtures() {
    let snap = |rs| conversation(REC_SESSION, rs);
    let q = user("user", "Question");
    let mut h = Harness::with_rows(REC_SESSION, vec![q.clone()]);
    h.send_all(&rec(
        "StoppedPartialTextAndFileKeepTheirChronologyAcrossHydration",
    ));
    let fid = h.find_kind(ActivityKind::File).id.clone();
    let newer = user("newer", "Next question");
    h.reconcile(snap(vec![q.clone(), newer.clone()]));
    let (ids1, st1) = (
        h.ids().into_iter().map(str::to_owned).collect::<Vec<_>>(),
        h.any_streaming(),
    );
    let mut fin = assistant("final", "Partial answer");
    fin.response_id = Some("r1".into());
    h.reconcile(snap(vec![q, fin, newer]));
    let mut idle = Harness::new(REC_SESSION);
    let lines = rec("SessionIdleSealsAllActivityAndLateDeltasCannotRestartSpinner");
    idle.send_all(&lines[..5]);
    let saved = idle.rows().to_vec();
    idle.send_all(&lines[5..]);
    let mut nf = Harness::new(REC_SESSION);
    let nfl = rec("NativeFinalSealsPreviewAndRejectsLateOrFractionalIndices");
    nf.send_at(&nfl, 0);
    let nf_err = nf.try_send(nfl[1].clone());
    nf.send_all(&nfl[2..]);
    let mut ord = Harness::new(REC_SESSION);
    let ol = rec("OldResponseStartStatusAndDeltasCannotInterruptNewResponse");
    ord.send_all(&ol[..4]);
    let cur = ord.snapshot().clone();
    for stale in &ol[4..9] {
        ord.send(stale.clone());
        assert_eq!(*ord.snapshot(), cur);
    }
    ord.send_all(&ol[9..]);
    asserts! { !st1; !idle.any_streaming(); !nf.rows()[0].is_streaming; ord.last().is_streaming; }
    chk! { nf_err => Err(ReducerError::Decode(_)); }
    eqs! {
        (ids1.iter().map(String::as_str).collect::<Vec<_>>(), h.ids()) => (vec!["user", "live:response:r1:0", fid.as_str(), "newer"], vec!["user", "final", fid.as_str(), "newer"]);
        (idle.rows(), idle.status()) => (saved.as_slice(), TurnStatus::Idle);
        (nf.texts(), rec_replay("NativeMessagesWithoutOptionalIndicesKeepEveryDelta").texts()) => (vec!["Hello world"], vec!["Hello world"]);
        ord.ids() => ["old-final", "live:response:new:0"];
    }
}

#[test]
fn reconciliation_calls_reasoning_secrets_and_elicitations() {
    let mut calls = Harness::new(REC_SESSION);
    let cl = rec("RepeatedToolCallIDsRemainResponseScopedAndOldCommitDoesNotConsumeNewPreview");
    calls.send_all(&cl[..6]);
    let mid_r = calls.last().response_id.clone();
    calls.send_all(&cl[6..]);
    let mut r = Harness::new(REC_SESSION);
    let rl = rec("ReasoningCommitReplayAndHydrationRetireOnlyCorrespondingSummary");
    let (before, last) = rl.split_at(rl.len() - 1);
    r.send_all(before);
    let s2 = item_row(
        r#"{"id":"summary2","type":"reasoning","response_id":"r1","summary":[{"type":"summary_text","text":"Second summary"}]}"#,
    );
    r.reconcile(conversation(REC_SESSION, vec![r.rows()[0].clone(), s2]));
    r.send_all(last);
    let err = rec_replay("ErrorLiveStatusStoredAndReplayBecomeOneReadableRow");
    let inc = rec_replay("IncompleteReasonIsVisibleAfterResponseStops");
    let mut st = Harness::new(REC_SESSION);
    let stl = rec("InvalidSessionStatusDoesNotPoisonMetadata");
    st.send_at(&stl, 0);
    let st_before = st.snapshot().clone();
    let st_ch = st.send_at(&stl, 1).changes;
    let mut sec = Harness::new(REC_SESSION);
    let sl = rec("StreamingStructuredToolOutputDoesNotLeakPartialSecrets");
    sec.send_at(&sl, 0);
    let sec0 = !sec.rows()[0].activity.as_ref().unwrap().details[0]
        .text
        .contains("PRIVATE");
    sec.send_at(&sl, 1);
    let det = &sec.rows()[0].activity.as_ref().unwrap().details[0].text;
    let mut el = Harness::new(REC_SESSION);
    let ell = rec("ResolvedElicitationReplayCannotReappearAndUnknownResolutionDoesNotStopResponse");
    el.send_all(&ell[..3]);
    let stale = el.snapshot().clone();
    el.send_all(&ell[3..]);
    el.reconcile(stale);
    asserts! { sec0; det.contains("Visible"); !det.contains("PRIVATE"); el.snapshot().pending_decisions().count() == 0; }
    eqs! {
        (mid_r.as_deref(), calls.ids(), r.ids()) => (Some("r2"), vec!["old-result", "new-result"], vec!["summary1", "summary2"]);
        (err.ids(), err.snapshot().header.failure_message.as_deref()) => (vec!["error1"], Some("Visible failure"));
        (inc.status(), inc.snapshot().header.failure_message.as_deref()) => (TurnStatus::Idle, Some("max_output_tokens"));
        (st_ch, st.snapshot(), el.status()) => (ChangeSet::default(), &st_before, TurnStatus::Running);
    }
}
fn spec_rows(spec: &[(u8, bool)]) -> Vec<Row> {
    let mut seen = BTreeSet::new();
    spec.iter()
        .filter(|(id, _)| seen.insert(*id))
        .map(|&(id, ed)| {
            assistant(
                &format!("row-{id}"),
                if ed { "text (edited)" } else { "text" },
            )
        })
        .collect()
}
proptest! {
    #[test]
    fn diff_then_apply_reproduces_any_reordering(
        old in prop::collection::vec((0_u8..24, any::<bool>()), 0..16),
        new in prop::collection::vec((0_u8..24, any::<bool>()), 0..16),
    ) {
        let (old, new) = (spec_rows(&old), spec_rows(&new));
        let ops = diff_rows(&old, &new);
        let mut patched = old;
        apply_row_ops(&mut patched, &ops).expect("ops apply");
        prop_assert_eq!(patched, new);
    }
}

#[test]
fn row_op_guards_and_swap() {
    let (a, b) = (user("a", "A"), assistant("b", "B"));
    let mut list = vec![user("a", "A")];
    eqs! { diff_rows(&[a.clone(), b.clone()], &[b.clone(), a]) => [RowOp::Remove { id: "b".into() }, RowOp::Insert { index: 0, row: b }]; }
    chk! {
        apply_row_ops(&mut list, &[RowOp::Update { index: 0, row: user("b", "B") }]) => Err(RowOpError::IdMismatch { .. });
        apply_row_ops(&mut list, &[RowOp::Remove { id: "zz".into() }]) => Err(RowOpError::MissingRow { .. });
        apply_row_ops(&mut list, &[RowOp::Insert { index: 5, row: user("c", "C") }]) => Err(RowOpError::OutOfBounds { .. });
    }
}
