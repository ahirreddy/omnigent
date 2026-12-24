//! Persisted item presentation, runtime context filtering, markers, live notices,
//! Codex async question replies, interrupt markers, subagent handbacks, and drawer hierarchy tests.

use omnigent_protocol::question_reply::QuestionReply;
use omnigent_protocol::{ConversationItem, FromWire as _};
use serde_json::json;

use super::{
    Harness, assistant, conversation, decode_items, events, fixture, fixture_items, parse_json,
    swift_snapshot,
};
use crate::reconcile::history_rows;
use crate::reducer::{
    Activity, ActivityKind, Attachment, AttachmentKind, ChangeSet, Row, RowRole, capitalized,
    display_text, project_item,
};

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
    let p = "items/EventParity--AllSixteenPersistedFamiliesHaveMeaningfulTypedPresentation.json";
    let items = fixture_items(p);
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
        assert!(row.activity_kind() == kind && !row.is_streaming);
        assert!(shown.contains(content) && !shown.contains("EMBEDDED_IMAGE_BYTES"));
    }
}

#[test]
fn error_routing_terminal_slash_resource_and_empty_summary_variants() {
    let act = |raw: &str| decode(raw).activity.unwrap();
    let er = r#"{"type":"error","code":"runner_error","message":"boom","title":"Sign-in needed","cause":"Expired","remediation":"omnigent login"}"#;
    let e = act(er);
    assert!(e.title == "Sign-in needed" && e.detail("remediation") == Some("omnigent login"));
    let i = act(r#"{"type":"error","code":"budget_exhausted","message":"Spent","level":"info"}"#);
    assert_eq!(i.status.as_deref(), Some("info"));
    let t = act(r#"{"type":"terminal_command","kind":"output","stdout":"out","stderr":"err"}"#);
    let heads: Vec<&str> = t.details.iter().map(|d| d.title.as_str()).collect();
    assert_eq!(heads, ["Standard output", "Standard error"]);
    let c = act(r#"{"type":"slash_command","name":"/r","kind":"command","output":"ok"}"#);
    let sk = act(r#"{"type":"slash_command","name":"/r","output":"ok"}"#);
    assert!(c.title.starts_with("Command") && sk.title.starts_with("Skill"));
    for spec in [
        r#"{"type":"routing_decision","model":"m","applied":false,"rationale":"Why","agent":"child"}|Would have picked m"#,
        r#"{"type":"resource_event","event_type":"session.resource.deleted","resource_type":"terminal","resource_id":"t1"}|Terminal deleted"#,
        r#"{"type":"web_search_call","action":{"type":"open_page","url":"https://x"}}|Open web page"#,
    ] {
        let (raw, title) = spec.split_once('|').unwrap();
        assert_eq!(act(raw).title, title);
    }
    for spec in [
        r#"{"type":"resource_event","event_type":"x.moved","resource_id":"r","resource_type":"file"}|updated"#,
        r#"{"type":"reasoning","summary":[]}|No public reasoning summary"#,
        r#"{"type":"compaction","summary":""}|Earlier context was summarized"#,
    ] {
        let (raw, needle) = spec.split_once('|').unwrap();
        assert!(display_text(&decode(raw)).contains(needle));
    }
}

#[test]
fn hidden_context_unknown_roles_redaction_and_attachments() {
    let p = "items/EventParity--ContextFilteringMatchesWholeLegacyNotificationNotLooseMarkers.json";
    let items = fixture_items(p);
    let one = |i: &ConversationItem| project_item(i).unwrap().map(|r| r.text);
    let shown: Vec<_> = items.iter().map(one).collect();
    let got: Vec<_> = shown.iter().map(Option::as_deref).collect();
    let want = [
        None,
        Some("System: Background task finished"),
        Some("Explain <task-notification> markup."),
        Some("<task-notification> this is an incomplete example"),
        Some("The phrase This session is being continued from a previous conversation is quoted."),
        None,
    ];
    assert_eq!(got, want);
    let bad_raw = r#"{"id":"m","type":"message","role":"system","content":"x"}"#;
    assert!(project_item(&serde_json::from_str::<ConversationItem>(bad_raw).unwrap()).is_err());
    let rp = "items/ConversationItemPresentation--NestedUnknownPayloadSanitizesCredentialsAndPrivateReasoning.json";
    let red_item = ConversationItem::from_value(fixture(rp)).unwrap();
    let red = project_item(&red_item).unwrap().unwrap();
    assert!(red.role == RowRole::Tool && red.activity_kind() == Some(ActivityKind::Unknown));
    assert!(!display_text(&red).contains("PRIVATE_"));
    assert_eq!(capitalized("in progress"), "In Progress");
    assert!(visible(r#"{"type":"brand_new","is_meta":true}"#).is_none());
    let ts_raw = r#"{"type":"message","role":"user","content":[{"type":"input_text","text":"hi"}],"created_at":1700000123}"#;
    assert_eq!(decode(ts_raw).created_at, Some(1_700_000_123));
    let r_raw = r#"{"type":"message","role":"assistant","content":[{"type":"output_text","text":"hello"},{"type":"brand_new_block","payload":{"x":1}},{"type":"input_image","image_url":"https://x/a.png"},{"type":"input_audio"},{"type":"input_video"}]}"#;
    let row = decode(r_raw);
    let act = row.activity.unwrap();
    let kinds: Vec<&str> = row.attachments.iter().map(|a| a.kind.as_str()).collect();
    assert!(act.title == "Message content" && act.details[0].title == "brand new block");
    assert_eq!(kinds, ["image", "audio", "video"]);
    let sc_raw = r#"{"type":"message","role":"user","content":[{"type":"input_text","text":"here"},{"type":"input_image","hidden":true,"image_url":"data:image/png;base64,aW1hZ2U="},{"type":"input_image","file_id":"","image_url":"data:image/png;base64,aW1hZ2U="},{"type":"input_image","image_url":"data:image/png;base64,aW1hZ2U=","file_id":"file_a"},{"type":"input_audio","data":"bytes"}]}"#;
    let scoped = decode(sc_raw);
    let refs: Vec<_> = scoped
        .attachments
        .iter()
        .map(|a| a.reference.as_deref())
        .collect();
    let want_refs = [Some("message-image/item-message/2"), Some("file_a"), None];
    assert!(refs == want_refs && !format!("{scoped:?}").contains("aW1hZ2U="));
}

#[test]
fn runtime_context_and_markers_project_with_session_links_and_drawer_routing() {
    let rows = history("items/TranscriptParity--RuntimeContextAndMarkers.json");
    let fmt = |row: &Row| {
        let (k, t, s) = row
            .activity
            .as_ref()
            .map_or(("-", row.text.as_str(), ""), |a| {
                (a.kind.as_str(), a.title.as_str(), a.summary.as_str())
            });
        format!("{} {} {k}: {t} | {s}", row.id, row.role.as_str())
    };
    let shown: Vec<String> = rows.iter().map(fmt).collect();
    let want = [
        "automation user -: Summarise the open issues. | ",
        "a1 assistant -: Three issues are open. | ",
        "delegated tool subagentMarker: Started | Explore auth",
        "returned tool subagentMarker: Failed | Explore auth",
        "timer tool systemNotice: Timer t1 fired | note: 'check the build'",
        "task tool systemNotice: Sub-agent t_abc completed | final answer",
        "terminal tool systemNotice: Terminal shell:s1 idle | ",
        "notification tool systemNotice: Background task completed | Background command \"make test\" completed (exit code 0)",
        "origin user -: Can you review PR 12?\nIt is small. | ",
        "typed-notice tool systemNotice: something brand new | ",
        "typed-continued user -: This session is being continued from a previous conversation, I said. | ",
        "todo-started tool taskMarker: Started | Write the tests",
        "plan tool taskMarker: Made a plan: Ship it \u{00B7} 2 tasks | ",
        "todo-done tool taskMarker: Completed | Write the tests",
        "terminal-receipt tool resource: Terminal created | Build terminal",
    ];
    assert_eq!(shown, want);
    let by_id = |id: &str| rows.iter().find(|r| r.id == id).unwrap();
    let drawer: Vec<&str> = rows
        .iter()
        .filter_map(|r| r.is_activity_only().then_some(r.id.as_str()))
        .collect();
    let ret = by_id("returned").activity.as_ref().unwrap();
    let orig = by_id("origin").origin_session_id.as_deref();
    assert!(orig == Some("sess_peer-1") && drawer == ["terminal-receipt"]);
    assert!(!ret.is_failure() && ret.detail("session") == Some("child-1"));
    let clean = |r: &Row| !r.text.contains("omnigent-automation-context");
    assert!(rows.iter().all(clean));
}

#[test]
fn live_notices_markers_background_tasks_and_question_replies() {
    use ActivityKind as K;
    let mut h = Harness::new("session1");
    let lines = events("TranscriptParity--LiveNoticesMarkersAndBackgroundTasks.jsonl");
    h.send_all(&lines[..2]);
    let bg = &h.state().background_tasks.as_ref().unwrap()[0];
    assert_eq!(h.state().background_task_count, Some(1));
    assert_eq!(bg.command.as_deref(), Some("gh run watch"));
    assert_eq!(h.send_at(&lines, 2).changes, ChangeSet::default());
    assert_eq!(h.rows(), []);
    h.send_all(&lines[3..6]);
    let got: Vec<_> = h
        .rows()
        .iter()
        .map(|r| (r.id.as_str(), r.role, r.activity_kind()))
        .collect();
    let d_row = ("delegated", RowRole::Tool, Some(K::SubagentMarker));
    let t_row = ("timer", RowRole::Tool, Some(K::SystemNotice));
    assert_eq!(got, [d_row, t_row, ("origin", RowRole::User, None)]);
    assert_eq!(h.last().origin_session_id.as_deref(), Some("sess_peer-1"));
    h.send_at(&lines, 6);
    assert_eq!(h.state().background_task_count, Some(0));
    let rows = history("items/TranscriptParity--CodexAsyncQuestionReplies.json");
    let qr = |q: Option<&str>, a: &str| QuestionReply {
        question: q.map(str::to_owned),
        answer: a.into(),
    };
    let quoted = "Explain this: <send_user_message_question_reply>[{\"answer\":\"Blue\",\"questionItemId\":\"[\\\"request_user_input_async\\\",\\\"call_abc\\\",0]\"}]</send_user_message_question_reply>";
    let reply_text = "\u{21AA} Re: Did you click Run after signing in?\nYes, I clicked Run";
    let bad_text = "<send_user_message_question_reply>\n[{</send_user_message_question_reply>";
    let summary: Vec<_> = rows
        .iter()
        .map(|r| (r.id.as_str(), r.text.as_str()))
        .collect();
    let want_sum = [
        ("reply", reply_text),
        ("several", "\u{21AA} Re: Color?\nBlue\n\nLarge"),
        ("from-session", "\u{21AA} Re: Which branch?\nMain"),
        ("quoted", quoted),
        ("malformed", bad_text),
    ];
    assert_eq!(summary, want_sum);
    let q = |i: usize| rows[i].question_replies.as_slice();
    let q0_q = Some("Did you click Run after signing in?");
    assert_eq!(q(0), [qr(q0_q, "Yes, I clicked Run")]);
    assert_eq!(q(1), [qr(Some("Color?"), "Blue"), qr(None, "Large")]);
    assert_eq!(q(2), [qr(Some("Which branch?"), "Main")]);
    assert!(q(3).is_empty() && q(4).is_empty());
    assert_eq!(rows[2].origin_session_id.as_deref(), Some("sess_peer-1"));
}

#[test]
fn interrupt_markers_and_stops_mark_only_cut_off_replies() {
    let p = "items/InterruptMarker--MarkersAreNotUserBubblesAndMarkTheCutOffReply.json";
    let items = fixture_items(p);
    let flagged: Vec<&str> = items
        .iter()
        .filter_map(|i| i.is_interrupt_marker().then_some(i.id.as_str()))
        .collect();
    assert!(items.len() == 9 && flagged == ["cancel1", "native1"]);
    for item in items.iter().filter(|i| i.is_interrupt_marker()) {
        assert!(item.is_hidden_context() && project_item(item) == Ok(None));
    }
    let fmt = |r: &Row| format!("{}:{}:{}", r.id, r.role.as_str(), u8::from(r.interrupted));
    let sum = |rs: &[Row]| rs.iter().map(fmt).collect::<Vec<_>>().join(" ");
    let want = "u1:user:0 a1:assistant:1 u2:user:0 a2:assistant:1 mention:user:0 lookalike:user:0 attached:user:0";
    assert_eq!(sum(&history_rows(&items).unwrap()), want);
    let keep = |i: &ConversationItem| i.id == "u1" || i.id == "cancel1";
    let u_only: Vec<_> = items.into_iter().filter(keep).collect();
    let ur = history_rows(&u_only).unwrap();
    assert!(ur.len() == 1 && !ur[0].interrupted);
    let mut h = Harness::new("session1");
    let lines = events("InterruptMarker--RunnerMarkerFromStreamMarksTheCutOffReply.jsonl");
    h.send_all(&lines[..4]);
    assert!(!h.last().interrupted && h.send_at(&lines, 4).effects.changed);
    assert!(h.last().id == "a1" && h.last().interrupted);
    h.send_at(&lines, 5);
    assert_eq!(sum(h.rows()), "u1:user:0 a1:assistant:1 u2:user:0");
    assert!(!h.send_at(&lines, 4).effects.changed);
    let pfx = "EventHierarchy--StopMarksOnlyCurrentReplyAndCompletionIsQuiet--";
    for name in [
        "response_cancelled",
        "session_interrupted",
        "response_completed",
    ] {
        let mut older = assistant("older", "Earlier answer");
        older.response_id = Some("previous".into());
        let mut s = Harness::from_snapshot(conversation("s1", vec![older]));
        s.send_all(&events(&format!("{pfx}{name}.jsonl")));
        let r = s.rows();
        assert!(r.len() == 2 && !r[0].interrupted && !r[1].is_streaming);
        assert!(
            r[1].interrupted == (name != "response_completed") && r[1].text == "Partial answer"
        );
    }
}

#[test]
fn handback_reports_promote_and_hide_receipts_across_history_stream_and_prepend() {
    fn shown(rows: &[Row]) -> Vec<(RowRole, Option<ActivityKind>, &str)> {
        rows.iter()
            .map(|r| (r.role, r.activity_kind(), r.text.as_str()))
            .collect()
    }
    let hb = |id: &str, call: &str, args: &str| json!({"id": id, "type": "function_call", "name": "SubagentHandback", "call_id": call, "arguments": args, "response_id": "r1", "status": "completed"});
    let res = |id: &str, call: &str| json!({"id": id, "type": "function_call_output", "call_id": call, "response_id": "r1", "output": r#"{"success":true,"message":"Report delivered."}"#, "status": "completed"});
    let proj = |vals: &[serde_json::Value]| history_rows(&decode_items(vals)).unwrap();
    let rep = |t| [(RowRole::Assistant, None, t)];
    let rows = proj(&[
        hb("fc_c2", "c2", r#"{"message":"**Audit** done."}"#),
        res("out_c2", "c2"),
    ]);
    assert!(shown(&rows) == rep("**Audit** done.") && rows[0].is_handback_report());
    let bad_kinds = [Some(ActivityKind::ToolCall), Some(ActivityKind::ToolResult)];
    for args in [r#"{"message":"  "}"#, "{}", r#"{"message":3}"#] {
        let r = proj(&[hb("fc_c1", "c1", args), res("out_c1", "c1")]);
        let kinds: Vec<_> = r.iter().map(Row::activity_kind).collect();
        assert_eq!(kinds, bad_kinds);
    }
    let mut send_msg = hb("fc_c4", "c4", r#"{"message":"hello"}"#);
    send_msg["name"] = json!("SendMessage");
    let other = proj(&[send_msg, res("out_c4", "c4")]);
    assert!(other.len() == 2 && other.iter().all(|r| r.role == RowRole::Tool));
    let done =
        |item| json!({"type": "response.output_item.done", "response_id": "r1", "item": item});
    let call = done(hb("fc_c2", "c2", r#"{"message":"All checks pass."}"#));
    let d_raw = r#"{"type":"response.function_call_output.delta","call_id":"c2","delta":"Report"}"#;
    let (delta, out) = (parse_json(d_raw), done(res("out_c2", "c2")));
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
    let want = [
        (RowRole::Assistant, None, "Report."),
        (RowRole::Assistant, None, "Starting."),
    ];
    assert_eq!(shown(h.rows()), want);
    let mut earlier = vec![assistant("before", "Before.")];
    earlier.extend(proj(&[res("retry", "c2")]));
    let ch = h.reducer.prepend_history(earlier);
    h.check(&ch);
    assert_eq!(h.ids(), ["before", "fc_c2", "a0"]);
}

#[test]
fn event_hierarchy_routes_drawer_and_preserves_failures() {
    use ActivityKind as K;
    let snap = swift_snapshot(&fixture("events/EventGallery--lifecycle.json"));
    let tr: Vec<&str> = snap.transcript_rows().map(|r| r.id.as_str()).collect();
    let lc: Vec<&str> = snap.lifecycle_rows().map(|r| r.id.as_str()).collect();
    assert_eq!(tr, ["lifecycle-user", "lifecycle-reply"]);
    assert_eq!(lc, ["lifecycle-created", "lifecycle-deleted"]);
    let ev = fixture("events/EventHierarchy--HistoryAndStreamUseSameLifecycleProjection.json");
    let item = ConversationItem::from_value(ev["item"].clone()).unwrap();
    let hist = project_item(&item).unwrap().unwrap();
    let mut h = Harness::new("s1");
    h.send(ev);
    let live_lc: Vec<_> = h.snapshot().lifecycle_rows().collect();
    assert!(live_lc == [&hist] && h.snapshot().transcript_rows().count() == 0);
    let act = |kind: K, title: &str, status: Option<&str>| {
        let (title, summary, status) = (title.into(), "Details".into(), status.map(str::to_owned));
        Activity {
            kind,
            title,
            summary,
            status,
            details: Vec::new(),
        }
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
    let att = Attachment {
        id: "a".into(),
        kind: AttachmentKind::File,
        title: "notes.txt".into(),
        reference: Some("file-1".into()),
        mime_type: None,
        is_embedded: false,
    };
    with_file.attachments.push(att);
    let term = tool(act(K::Terminal, "Terminal output", Some("completed")));
    assert!(!with_file.is_activity_only() && !term.is_activity_only());
    for st in ["cancelled", "canceled", "completed"] {
        assert!(act(K::ClientTask, "Task", Some(st)).is_routine_lifecycle());
    }
    for st in ["desktop_required", "running", "failed"] {
        assert!(!act(K::ClientTask, "Task", Some(st)).is_routine_lifecycle());
    }
}
