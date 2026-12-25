//! Persisted item presentation, runtime context filtering, markers, live notices,
//! Codex async question replies, interrupt markers, subagent handbacks, and drawer hierarchy tests.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::{
    Harness, assistant, conversation, decode_items, events, fixture, fixture_items, parse_json,
    swift_snapshot,
};
use crate::reconcile::history_rows;
use crate::reducer::{
    Activity, ActivityKind, Attachment, AttachmentKind, ChangeSet, Row, RowRole, capitalized,
    display_text, project_item,
};
use crate::testing::{asserts, eqs, for_cases};
use omnigent_protocol::question_reply::QuestionReply;
use omnigent_protocol::{ConversationItem, FromWire as _};
use serde_json::json;
fn history(path: &str) -> Vec<Row> {
    history_rows(&fixture_items(path)).expect("projects")
}
fn visible(raw: &str) -> Option<Row> {
    let mut fields = parse_json(raw);
    let ty = fields["type"].as_str().expect("type").to_owned();
    let map = fields.as_object_mut().expect("object");
    map.insert("id".into(), format!("item-{ty}").into());
    map.insert("response_id".into(), "fixture-response".into());
    map.insert("status".into(), "completed".into());
    project_item(&ConversationItem::from_value(fields).expect("decodes")).expect("projects")
}
fn decode(raw: &str) -> Row {
    visible(raw).expect("visible")
}

#[test]
fn all_sixteen_persisted_families_project_typed_presentation() {
    use ActivityKind as K;
    let items = fixture_items(
        "items/EventParity--AllSixteenPersistedFamiliesHaveMeaningfulTypedPresentation.json",
    );
    let expected = [
        (None, "Visible reply"),
        (Some(K::ToolCall), "typed query"),
        (Some(K::ToolResult), "Visible tool result"),
        (Some(K::Error), "Visible failure"),
        (Some(K::Reasoning), "Visible summary"),
        (Some(K::Compaction), "Visible compacted summary"),
        (Some(K::Command), "/example:review current changes"),
        (Some(K::Routing), "fixture-model"),
        (Some(K::Terminal), "echo display-only"),
        (Some(K::NativeTool), "fixture search"),
        (Some(K::NativeTool), "fixture document"),
        (Some(K::NativeTool), "print('display-only')"),
        (Some(K::NativeTool), "screenshot"),
        (Some(K::NativeTool), "A fixture landscape"),
        (Some(K::NativeTool), "fixture MCP query"),
        (Some(K::NativeTool), "fixture-discovery"),
    ];
    assert_eq!(items.len(), 16);
    for (item, (kind, content)) in items.iter().zip(expected) {
        let row = project_item(item).unwrap().unwrap();
        let shown = display_text(&row);
        assert!(
            row.activity_kind() == kind
                && !row.is_streaming
                && shown.contains(content)
                && !shown.contains("EMBEDDED_IMAGE_BYTES")
        );
    }
}

#[test]
fn error_routing_terminal_slash_resource_and_empty_summary_variants() {
    let act = |raw: &str| decode(raw).activity.unwrap();
    let e = act(
        r#"{"type":"error","code":"runner_error","message":"boom","title":"Sign-in needed","cause":"Expired","remediation":"omnigent login"}"#,
    );
    let i = act(r#"{"type":"error","code":"budget_exhausted","message":"Spent","level":"info"}"#);
    let t = act(r#"{"type":"terminal_command","kind":"output","stdout":"out","stderr":"err"}"#);
    let c = act(r#"{"type":"slash_command","name":"/r","kind":"command","output":"ok"}"#);
    let sk = act(r#"{"type":"slash_command","name":"/r","output":"ok"}"#);
    asserts! { c.title.starts_with("Command"); sk.title.starts_with("Skill"); }
    eqs! {
        (e.title.as_str(), e.detail("remediation"), i.status.as_deref()) => ("Sign-in needed", Some("omnigent login"), Some("info"));
        t.details.iter().map(|d| d.title.as_str()).collect::<Vec<_>>() => ["Standard output", "Standard error"];
    }
    for_cases! { (raw, title) in {
        (r#"{"type":"routing_decision","model":"m","applied":false,"rationale":"Why","agent":"child"}"#, "Would have picked m");
        (r#"{"type":"resource_event","event_type":"session.resource.deleted","resource_type":"terminal","resource_id":"t1"}"#, "Terminal deleted");
        (r#"{"type":"web_search_call","action":{"type":"open_page","url":"https://x"}}"#, "Open web page");
    } { assert_eq!(act(raw).title, title); }}
    for_cases! { (raw, needle) in {
        (r#"{"type":"resource_event","event_type":"x.moved","resource_id":"r","resource_type":"file"}"#, "updated");
        (r#"{"type":"reasoning","summary":[]}"#, "No public reasoning summary");
        (r#"{"type":"compaction","summary":""}"#, "Earlier context was summarized");
    } { assert!(display_text(&decode(raw)).contains(needle)); }}
}

#[test]
fn hidden_context_unknown_roles_redaction_and_attachments() {
    let items = fixture_items(
        "items/EventParity--ContextFilteringMatchesWholeLegacyNotificationNotLooseMarkers.json",
    );
    let shown: Vec<_> = items
        .iter()
        .map(|i| project_item(i).unwrap().map(|r| r.text))
        .collect();
    let red = project_item(&ConversationItem::from_value(fixture("items/ConversationItemPresentation--NestedUnknownPayloadSanitizesCredentialsAndPrivateReasoning.json")).unwrap()).unwrap().unwrap();
    let row = decode(
        r#"{"type":"message","role":"assistant","content":[{"type":"output_text","text":"hello"},{"type":"brand_new_block","payload":{"x":1}},{"type":"input_image","image_url":"https://x/a.png"},{"type":"input_audio"},{"type":"input_video"}]}"#,
    );
    let act = row.activity.unwrap();
    let scoped = decode(
        r#"{"type":"message","role":"user","content":[{"type":"input_text","text":"here"},{"type":"input_image","hidden":true,"image_url":"data:image/png;base64,aW1hZ2U="},{"type":"input_image","file_id":"","image_url":"data:image/png;base64,aW1hZ2U="},{"type":"input_image","image_url":"data:image/png;base64,aW1hZ2U=","file_id":"file_a"},{"type":"input_audio","data":"bytes"}]}"#,
    );
    asserts! {
        project_item(&serde_json::from_str::<ConversationItem>(r#"{"id":"m","type":"message","role":"system","content":"x"}"#).unwrap()).is_err();
        !display_text(&red).contains("PRIVATE_");
        visible(r#"{"type":"brand_new","is_meta":true}"#).is_none();
        !format!("{scoped:?}").contains("aW1hZ2U=");
    }
    eqs! {
        shown.iter().map(Option::as_deref).collect::<Vec<_>>() => [None, Some("System: Background task finished"), Some("Explain <task-notification> markup."), Some("<task-notification> this is an incomplete example"), Some("The phrase This session is being continued from a previous conversation is quoted."), None];
        (red.role, red.activity_kind(), capitalized("in progress")) => (RowRole::Tool, Some(ActivityKind::Unknown), "In Progress".to_owned());
        decode(r#"{"type":"message","role":"user","content":[{"type":"input_text","text":"hi"}],"created_at":1700000123}"#).created_at => Some(1_700_000_123);
        (act.title.as_str(), act.details[0].title.as_str()) => ("Message content", "brand new block");
        row.attachments.iter().map(|a| a.kind.as_str()).collect::<Vec<_>>() => ["image", "audio", "video"];
        scoped.attachments.iter().map(|a| a.reference.as_deref()).collect::<Vec<_>>() => [Some("message-image/item-message/2"), Some("file_a"), None];
    }
}

#[test]
fn runtime_context_and_markers_project_with_session_links_and_drawer_routing() {
    let rows = history("items/TranscriptParity--RuntimeContextAndMarkers.json");
    let shown: Vec<String> = rows
        .iter()
        .map(|row| {
            let (k, t, s) = row
                .activity
                .as_ref()
                .map_or(("-", row.text.as_str(), ""), |a| {
                    (a.kind.as_str(), a.title.as_str(), a.summary.as_str())
                });
            format!("{} {} {k}: {t} | {s}", row.id, row.role.as_str())
        })
        .collect();
    let by_id = |id: &str| rows.iter().find(|r| r.id == id).unwrap();
    let drawer: Vec<&str> = rows
        .iter()
        .filter_map(|r| r.is_activity_only().then_some(r.id.as_str()))
        .collect();
    let ret = by_id("returned").activity.as_ref().unwrap();
    asserts! { !ret.is_failure(); rows.iter().all(|r| !r.text.contains("omnigent-automation-context")); }
    eqs! {
        shown => [
            "automation user -: Summarise the open issues. | ", "a1 assistant -: Three issues are open. | ",
            "delegated tool subagentMarker: Started | Explore auth", "returned tool subagentMarker: Failed | Explore auth",
            "timer tool systemNotice: Timer t1 fired | note: 'check the build'", "task tool systemNotice: Sub-agent t_abc completed | final answer",
            "terminal tool systemNotice: Terminal shell:s1 idle | ",
            "notification tool systemNotice: Background task completed | Background command \"make test\" completed (exit code 0)",
            "origin user -: Can you review PR 12?\nIt is small. | ", "typed-notice tool systemNotice: something brand new | ",
            "typed-continued user -: This session is being continued from a previous conversation, I said. | ",
            "todo-started tool taskMarker: Started | Write the tests", "plan tool taskMarker: Made a plan: Ship it \u{00B7} 2 tasks | ",
            "todo-done tool taskMarker: Completed | Write the tests", "terminal-receipt tool resource: Terminal created | Build terminal",
        ];
        (by_id("origin").origin_session_id.as_deref(), drawer, ret.detail("session")) => (Some("sess_peer-1"), vec!["terminal-receipt"], Some("child-1"));
    }
}

#[test]
fn live_notices_markers_background_tasks_and_question_replies() {
    use ActivityKind as K;
    let mut h = Harness::new("session1");
    let lines = events("TranscriptParity--LiveNoticesMarkersAndBackgroundTasks.jsonl");
    h.send_all(&lines[..2]);
    let (bg_cnt, bg_cmd) = (
        h.state().background_task_count,
        h.state().background_tasks.as_ref().unwrap()[0]
            .command
            .clone(),
    );
    let ch2 = h.send_at(&lines, 2).changes;
    assert_eq!(h.rows().len(), 0);
    h.send_all(&lines[3..6]);
    let got: Vec<_> = h
        .rows()
        .iter()
        .map(|r| (r.id.clone(), r.role, r.activity_kind()))
        .collect();
    let orig = h.last().origin_session_id.clone();
    h.send_at(&lines, 6);
    let rows = history("items/TranscriptParity--CodexAsyncQuestionReplies.json");
    let qr = |q: Option<&str>, a: &str| QuestionReply {
        question: q.map(str::to_owned),
        answer: a.into(),
    };
    let quoted = "Explain this: <send_user_message_question_reply>[{\"answer\":\"Blue\",\"questionItemId\":\"[\\\"request_user_input_async\\\",\\\"call_abc\\\",0]\"}]</send_user_message_question_reply>";
    let q = |i: usize| rows[i].question_replies.as_slice();
    asserts! { q(3).is_empty(); q(4).is_empty(); }
    eqs! {
        (bg_cnt, bg_cmd.as_deref(), ch2, h.state().background_task_count) => (Some(1), Some("gh run watch"), ChangeSet::default(), Some(0));
        got => [("delegated".into(), RowRole::Tool, Some(K::SubagentMarker)), ("timer".into(), RowRole::Tool, Some(K::SystemNotice)), ("origin".into(), RowRole::User, None)];
        (orig.as_deref(), rows[2].origin_session_id.as_deref()) => (Some("sess_peer-1"), Some("sess_peer-1"));
        rows.iter().map(|r| (r.id.as_str(), r.text.as_str())).collect::<Vec<_>>() => [
            ("reply", "\u{21AA} Re: Did you click Run after signing in?\nYes, I clicked Run"),
            ("several", "\u{21AA} Re: Color?\nBlue\n\nLarge"), ("from-session", "\u{21AA} Re: Which branch?\nMain"),
            ("quoted", quoted), ("malformed", "<send_user_message_question_reply>\n[{</send_user_message_question_reply>"),
        ];
        q(0) => [qr(Some("Did you click Run after signing in?"), "Yes, I clicked Run")];
        q(1) => [qr(Some("Color?"), "Blue"), qr(None, "Large")];
        q(2) => [qr(Some("Which branch?"), "Main")];
    }
}

#[test]
fn interrupt_markers_and_stops_mark_only_cut_off_replies() {
    let items =
        fixture_items("items/InterruptMarker--MarkersAreNotUserBubblesAndMarkTheCutOffReply.json");
    let flagged: Vec<String> = items
        .iter()
        .filter(|i| i.is_interrupt_marker())
        .map(|i| i.id.clone())
        .collect();
    assert_eq!(items.len(), 9);
    for item in items.iter().filter(|i| i.is_interrupt_marker()) {
        assert!(item.is_hidden_context() && project_item(item) == Ok(None));
    }
    let sum = |rs: &[Row]| {
        rs.iter()
            .map(|r| format!("{}:{}:{}", r.id, r.role.as_str(), u8::from(r.interrupted)))
            .collect::<Vec<_>>()
            .join(" ")
    };
    let hist_sum = sum(&history_rows(&items).unwrap());
    let u_only: Vec<_> = items
        .into_iter()
        .filter(|i| i.id == "u1" || i.id == "cancel1")
        .collect();
    let ur = history_rows(&u_only).unwrap();
    let mut h = Harness::new("session1");
    let lines = events("InterruptMarker--RunnerMarkerFromStreamMarksTheCutOffReply.jsonl");
    h.send_all(&lines[..4]);
    let pre_intr = h.last().interrupted;
    let changed4 = h.send_at(&lines, 4).effects.changed;
    let (mid_id, mid_intr) = (h.last().id.clone(), h.last().interrupted);
    h.send_at(&lines, 5);
    let stream_sum = sum(h.rows());
    let dup4 = h.send_at(&lines, 4).effects.changed;
    for name in [
        "response_cancelled",
        "session_interrupted",
        "response_completed",
    ] {
        let mut older = assistant("older", "Earlier answer");
        older.response_id = Some("previous".into());
        let mut s = Harness::from_snapshot(conversation("s1", vec![older]));
        s.send_all(&events(&format!(
            "EventHierarchy--StopMarksOnlyCurrentReplyAndCompletionIsQuiet--{name}.jsonl"
        )));
        let r = s.rows();
        assert!(
            r.len() == 2
                && !r[0].interrupted
                && !r[1].is_streaming
                && r[1].interrupted == (name != "response_completed")
                && r[1].text == "Partial answer"
        );
    }
    asserts! { ur.len() == 1; !ur[0].interrupted; !pre_intr; changed4; mid_intr; !dup4; }
    eqs! {
        flagged => ["cancel1", "native1"];
        hist_sum => "u1:user:0 a1:assistant:1 u2:user:0 a2:assistant:1 mention:user:0 lookalike:user:0 attached:user:0";
        (mid_id.as_str(), stream_sum.as_str()) => ("a1", "u1:user:0 a1:assistant:1 u2:user:0");
    }
}

#[test]
fn handback_reports_promote_and_hide_receipts_across_history_stream_and_prepend() {
    let shown = |rows: &[Row]| {
        rows.iter()
            .map(|r| (r.role, r.activity_kind(), r.text.clone()))
            .collect::<Vec<_>>()
    };
    let hb = |id: &str, call: &str, args: &str| json!({"id": id, "type": "function_call", "name": "SubagentHandback", "call_id": call, "arguments": args, "response_id": "r1", "status": "completed"});
    let res = |id: &str, call: &str| json!({"id": id, "type": "function_call_output", "call_id": call, "response_id": "r1", "output": r#"{"success":true,"message":"Report delivered."}"#, "status": "completed"});
    let proj = |vals: &[serde_json::Value]| history_rows(&decode_items(vals)).unwrap();
    let rep = |t: &str| vec![(RowRole::Assistant, None, t.to_owned())];
    let rows = proj(&[
        hb("fc_c2", "c2", r#"{"message":"**Audit** done."}"#),
        res("out_c2", "c2"),
    ]);
    for args in [r#"{"message":"  "}"#, "{}", r#"{"message":3}"#] {
        let r = proj(&[hb("fc_c1", "c1", args), res("out_c1", "c1")]);
        assert_eq!(
            r.iter().map(Row::activity_kind).collect::<Vec<_>>(),
            [Some(ActivityKind::ToolCall), Some(ActivityKind::ToolResult)]
        );
    }
    let mut send_msg = hb("fc_c4", "c4", r#"{"message":"hello"}"#);
    send_msg["name"] = json!("SendMessage");
    let other = proj(&[send_msg, res("out_c4", "c4")]);
    let done =
        |item| json!({"type": "response.output_item.done", "response_id": "r1", "item": item});
    let (call, delta, out) = (
        done(hb("fc_c2", "c2", r#"{"message":"All checks pass."}"#)),
        parse_json(
            r#"{"type":"response.function_call_output.delta","call_id":"c2","delta":"Report"}"#,
        ),
        done(res("out_c2", "c2")),
    );
    for seq in [
        [call.clone(), delta.clone(), out.clone()],
        [delta, out, call],
    ] {
        let mut h = Harness::new("child");
        h.send_str(r#"{"type":"response.in_progress","response_id":"r1"}"#);
        h.send_all(&seq);
        assert_eq!(shown(h.rows()), rep("All checks pass."));
    }
    let mut init = vec![assistant("a0", "Starting.")];
    init.extend(proj(&[res("out_c2", "c2")]));
    let mut h = Harness::with_rows("child", init);
    let ch = h
        .reducer
        .prepend_history(proj(&[hb("fc_c2", "c2", r#"{"message":"Report."}"#)]));
    h.check(&ch);
    let after_first = shown(h.rows());
    let mut earlier = vec![assistant("before", "Before.")];
    earlier.extend(proj(&[res("retry", "c2")]));
    let ch2 = h.reducer.prepend_history(earlier);
    h.check(&ch2);
    asserts! { rows[0].is_handback_report(); other.len() == 2; other.iter().all(|r| r.role == RowRole::Tool); }
    eqs! {
        shown(&rows) => rep("**Audit** done.");
        after_first => [(RowRole::Assistant, None, "Report.".into()), (RowRole::Assistant, None, "Starting.".into())];
        h.ids() => ["before", "fc_c2", "a0"];
    }
}

#[test]
fn event_hierarchy_routes_drawer_and_preserves_failures() {
    use ActivityKind as K;
    let snap = swift_snapshot(&fixture("events/EventGallery--lifecycle.json"));
    let ev = fixture("events/EventHierarchy--HistoryAndStreamUseSameLifecycleProjection.json");
    let hist = project_item(&ConversationItem::from_value(ev["item"].clone()).unwrap())
        .unwrap()
        .unwrap();
    let mut h = Harness::new("s1");
    h.send(ev);
    let act = |kind: K, title: &str, status: Option<&str>| Activity {
        kind,
        title: title.into(),
        summary: "Details".into(),
        status: status.map(str::to_owned),
        details: Vec::new(),
    };
    let tool = |a: Activity| {
        let mut r = Row::text("row", RowRole::Tool, "");
        r.activity = Some(a);
        r
    };
    for kind in [
        K::Resource,
        K::ClientTask,
        K::Error,
        K::Terminal,
        K::Unknown,
    ] {
        for st in ["failed", "error", "denied"] {
            let f = act(kind, "Failure", Some(st));
            assert!(f.is_failure() && !tool(f).is_activity_only());
        }
    }
    let mut with_file = tool(act(K::Resource, "File created", None));
    with_file.attachments.push(Attachment {
        id: "a".into(),
        kind: AttachmentKind::File,
        title: "notes.txt".into(),
        reference: Some("file-1".into()),
        mime_type: None,
        is_embedded: false,
    });
    let term = tool(act(K::Terminal, "Terminal output", Some("completed")));
    for st in ["cancelled", "canceled", "completed"] {
        assert!(act(K::ClientTask, "Task", Some(st)).is_routine_lifecycle());
    }
    for st in ["desktop_required", "running", "failed"] {
        assert!(!act(K::ClientTask, "Task", Some(st)).is_routine_lifecycle());
    }
    asserts! { !with_file.is_activity_only(); !term.is_activity_only(); h.snapshot().transcript_rows().count() == 0; }
    eqs! {
        snap.transcript_rows().map(|r| r.id.as_str()).collect::<Vec<_>>() => ["lifecycle-user", "lifecycle-reply"];
        snap.lifecycle_rows().map(|r| r.id.as_str()).collect::<Vec<_>>() => ["lifecycle-created", "lifecycle-deleted"];
        h.snapshot().lifecycle_rows().collect::<Vec<_>>() => [&hist];
    }
}
