//! Event hierarchy: transcript vs activity-drawer classification and interruption scoping.

use omnigent_protocol::{ConversationItem, FromWire};

use super::{Harness, assistant, conversation, events, fixture, swift_snapshot};
use crate::reducer::{
    Activity, ActivityKind, Attachment, AttachmentKind, Row, RowRole, project_item,
};

#[test]
fn routine_receipts_route_to_activity_drawer_consistently_in_history_and_stream() {
    let snapshot = swift_snapshot(&fixture("events/EventGallery--lifecycle.json"));
    let transcript: Vec<&str> = snapshot.transcript_rows().map(|r| r.id.as_str()).collect();
    let lifecycle: Vec<&str> = snapshot.lifecycle_rows().map(|r| r.id.as_str()).collect();
    assert_eq!(transcript, ["lifecycle-user", "lifecycle-reply"]);
    assert_eq!(lifecycle, ["lifecycle-created", "lifecycle-deleted"]);

    let event = fixture("events/EventHierarchy--HistoryAndStreamUseSameLifecycleProjection.json");
    let item = ConversationItem::from_value(event["item"].clone()).expect("item decodes");
    let historical = project_item(&item).expect("projects").expect("visible");
    let mut harness = Harness::new("s1");
    harness.send(event);
    assert_eq!(
        harness.snapshot().lifecycle_rows().collect::<Vec<_>>(),
        vec![&historical]
    );
    assert_eq!(harness.snapshot().transcript_rows().count(), 0);
}

#[test]
fn failures_attachments_terminal_output_and_active_client_tasks_stay_visible() {
    let activity = |kind: ActivityKind, title: &str, status: Option<&str>| Activity {
        kind,
        title: title.to_owned(),
        summary: "Details".to_owned(),
        status: status.map(str::to_owned),
        details: Vec::new(),
    };
    let tool_row = |act: Activity| {
        let mut row = Row::text("row", RowRole::Tool, "");
        row.activity = Some(act);
        row
    };

    for kind in [
        ActivityKind::Resource,
        ActivityKind::ClientTask,
        ActivityKind::Error,
        ActivityKind::Terminal,
        ActivityKind::Unknown,
    ] {
        for status in ["failed", "error", "denied"] {
            let failure = activity(kind, "Failure", Some(status));
            assert!(failure.is_failure() && !tool_row(failure).is_activity_only());
        }
    }

    let mut with_file = tool_row(activity(ActivityKind::Resource, "File created", None));
    with_file.attachments.push(Attachment {
        id: "a".to_owned(),
        kind: AttachmentKind::File,
        title: "notes.txt".to_owned(),
        reference: Some("file-1".to_owned()),
        mime_type: None,
        is_embedded: false,
    });
    assert!(!with_file.is_activity_only());
    assert!(
        !tool_row(activity(
            ActivityKind::Terminal,
            "Terminal output",
            Some("completed")
        ))
        .is_activity_only()
    );

    for status in ["cancelled", "canceled", "completed"] {
        assert!(activity(ActivityKind::ClientTask, "Task", Some(status)).is_routine_lifecycle());
    }
    for status in ["desktop_required", "running", "failed"] {
        assert!(!activity(ActivityKind::ClientTask, "Task", Some(status)).is_routine_lifecycle());
    }
}

#[test]
fn stop_marks_only_current_reply_and_completion_is_quiet() {
    for (name, interrupted) in [
        ("response_cancelled", true),
        ("session_interrupted", true),
        ("response_completed", false),
    ] {
        let mut older = assistant("older", "Earlier answer");
        older.response_id = Some("previous".to_owned());
        let mut harness = Harness::from_snapshot(conversation("s1", vec![older]));
        harness.send_all(&events(&format!(
            "EventHierarchy--StopMarksOnlyCurrentReplyAndCompletionIsQuiet--{name}.jsonl"
        )));
        let rows = &harness.snapshot().rows;
        assert_eq!(rows.len(), 2, "{name}");
        assert!(!rows[0].interrupted && !rows[1].is_streaming, "{name}");
        assert_eq!(rows[1].interrupted, interrupted, "{name}");
        assert_eq!(rows[1].text, "Partial answer", "{name}");
    }
}
