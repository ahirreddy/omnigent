//! Persisted conversation item presentation, context filtering, redaction, and attachment tests.

use omnigent_protocol::{ConversationItem, FromWire};
use serde_json::{Value, json};

use super::fixture;
use crate::reducer::{ActivityKind, Row, RowRole, capitalized, display_text, project_item};

fn visible(item_type: &str, mut fields: Value) -> Option<Row> {
    fields["id"] = json!(format!("item-{item_type}"));
    fields["type"] = json!(item_type);
    fields["response_id"] = json!("fixture-response");
    fields["status"] = json!("completed");
    project_item(&ConversationItem::from_value(fields).expect("decodes")).expect("projects")
}

fn decode(item_type: &str, fields: Value) -> Row {
    visible(item_type, fields).expect("visible")
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn all_sixteen_persisted_families_project_typed_presentation() {
    let cases: [(&str, Option<ActivityKind>, Value, &str); 16] = [
        (
            "message",
            None,
            json!({"role":"assistant","content":[{"type":"output_text","text":"Visible reply"}]}),
            "Visible reply",
        ),
        (
            "function_call",
            Some(ActivityKind::ToolCall),
            json!({"name":"lookup","arguments":"{\"query\":\"typed query\"}","call_id":"call"}),
            "typed query",
        ),
        (
            "function_call_output",
            Some(ActivityKind::ToolResult),
            json!({"call_id":"call","output":"Visible tool result"}),
            "Visible tool result",
        ),
        (
            "error",
            Some(ActivityKind::Error),
            json!({"code":"unavailable","source":"execution","message":"Visible failure"}),
            "Visible failure",
        ),
        (
            "reasoning",
            Some(ActivityKind::Reasoning),
            json!({"summary":[{"type":"summary_text","text":"Visible summary"}]}),
            "Visible summary",
        ),
        (
            "compaction",
            Some(ActivityKind::Compaction),
            json!({"summary":"Visible compacted summary","token_count":120}),
            "Visible compacted summary",
        ),
        (
            "slash_command",
            Some(ActivityKind::Command),
            json!({"name":"example:review","arguments":"current changes","output":"Reviewed"}),
            "/example:review current changes",
        ),
        (
            "routing_decision",
            Some(ActivityKind::Routing),
            json!({"model":"fixture-model","applied":true,"rationale":"Fit"}),
            "fixture-model",
        ),
        (
            "terminal_command",
            Some(ActivityKind::Terminal),
            json!({"kind":"input","input":"echo display-only"}),
            "echo display-only",
        ),
        (
            "web_search_call",
            Some(ActivityKind::NativeTool),
            json!({"action":{"type":"search","query":"fixture search"}}),
            "fixture search",
        ),
        (
            "file_search_call",
            Some(ActivityKind::NativeTool),
            json!({"queries":["fixture document"]}),
            "fixture document",
        ),
        (
            "code_interpreter_call",
            Some(ActivityKind::NativeTool),
            json!({"code":"print('ok')","outputs":[{"type":"logs","logs":"ok"}]}),
            "print('ok')",
        ),
        (
            "computer_call",
            Some(ActivityKind::NativeTool),
            json!({"action":{"type":"screenshot"}}),
            "screenshot",
        ),
        (
            "image_generation_call",
            Some(ActivityKind::NativeTool),
            json!({"revised_prompt":"A landscape","result":"EMBEDDED_IMAGE_BYTES"}),
            "A landscape",
        ),
        (
            "mcp_call",
            Some(ActivityKind::NativeTool),
            json!({"name":"lookup","server_label":"srv","arguments":"{\"q\":\"mcp\"}","output":"res"}),
            "mcp",
        ),
        (
            "mcp_list_tools",
            Some(ActivityKind::NativeTool),
            json!({"server_label":"fixture-discovery","tools":[{"name":"lookup"}]}),
            "fixture-discovery",
        ),
    ];
    for (item_type, kind, fields, content) in cases {
        let row = decode(item_type, fields);
        assert_eq!(row.activity_kind(), kind, "{item_type}");
        let shown = display_text(&row);
        assert!(shown.contains(content), "{item_type}: {shown}");
        assert!(!shown.contains("EMBEDDED_IMAGE_BYTES"));
        assert!(!row.is_streaming);
    }
}

#[test]
fn error_routing_terminal_slash_resource_and_empty_summary_variants() {
    let titled = decode(
        "error",
        json!({"code":"runner_error","message":"boom","title":"Sign-in needed","cause":"Expired","remediation":"omnigent login"}),
    );
    let act = titled.activity.unwrap();
    assert_eq!(
        (act.title.as_str(), act.detail("remediation")),
        ("Sign-in needed", Some("omnigent login"))
    );
    let notice = decode(
        "error",
        json!({"code":"budget_exhausted","message":"Spent","level":"info"}),
    );
    assert_eq!(notice.activity.unwrap().status.as_deref(), Some("info"));

    let suggestion = decode(
        "routing_decision",
        json!({"model":"m","applied":false,"rationale":"Why","agent":"child"}),
    );
    assert_eq!(suggestion.activity.unwrap().title, "Would have picked m");

    let term_out = decode(
        "terminal_command",
        json!({"kind":"output","stdout":"out","stderr":"err"}),
    );
    let term_activity = term_out.activity.unwrap();
    let headings: Vec<&str> = term_activity
        .details
        .iter()
        .map(|d| d.title.as_str())
        .collect();
    assert_eq!(headings, ["Standard output", "Standard error"]);

    let cmd = decode(
        "slash_command",
        json!({"name":"/r","kind":"command","output":"ok"}),
    );
    let skill = decode("slash_command", json!({"name":"/r","output":"ok"}));
    assert!(cmd.activity.unwrap().title.starts_with("Command"));
    assert!(skill.activity.unwrap().title.starts_with("Skill"));

    let deleted = decode(
        "resource_event",
        json!({"event_type":"session.resource.deleted","resource_type":"terminal","resource_id":"t1"}),
    );
    assert_eq!(deleted.activity.unwrap().title, "Terminal deleted");
    let updated = decode(
        "resource_event",
        json!({"event_type":"x.moved","resource_id":"r","resource_type":"file"}),
    );
    assert!(display_text(&updated).contains("updated"));

    assert_eq!(
        decode(
            "web_search_call",
            json!({"action":{"type":"open_page","url":"https://x"}})
        )
        .activity
        .unwrap()
        .title,
        "Open web page"
    );
    assert!(
        display_text(&decode("reasoning", json!({"summary": []})))
            .contains("No public reasoning summary")
    );
    assert!(
        display_text(&decode("compaction", json!({"summary": ""})))
            .contains("Earlier context was summarized")
    );
}

#[test]
fn hidden_context_unknown_roles_redaction_timestamps_and_meta_items() {
    let items = fixture(
        "items/EventParity--ContextFilteringMatchesWholeLegacyNotificationNotLooseMarkers.json",
    );
    let shown: Vec<Option<String>> = items
        .as_array()
        .expect("items")
        .iter()
        .map(|item| {
            let item = ConversationItem::from_value(item.clone()).expect("decodes");
            project_item(&item).expect("projects").map(|row| row.text)
        })
        .collect();
    assert_eq!(
        shown,
        [
            None,
            Some("System: Background task finished".to_owned()),
            Some("Explain <task-notification> markup.".to_owned()),
            Some("<task-notification> this is an incomplete example".to_owned()),
            Some("The phrase This session is being continued from a previous conversation is quoted.".to_owned()),
            None,
        ]
    );
    let bad_role = ConversationItem::from_value(
        json!({"id":"m","type":"message","role":"system","content":"x"}),
    )
    .unwrap();
    assert!(project_item(&bad_role).is_err());

    let redacted_raw = fixture(
        "items/ConversationItemPresentation--NestedUnknownPayloadSanitizesCredentialsAndPrivateReasoning.json",
    );
    let redacted = project_item(&ConversationItem::from_value(redacted_raw).unwrap())
        .unwrap()
        .unwrap();
    assert_eq!(
        (redacted.role, redacted.activity_kind()),
        (RowRole::Tool, Some(ActivityKind::Unknown))
    );
    assert!(!display_text(&redacted).contains("PRIVATE_"));
    assert_eq!(capitalized("in progress"), "In Progress");

    assert_eq!(visible("brand_new", json!({"is_meta": true})), None);
    assert_eq!(
        decode("message", json!({"role":"user","content":[{"type":"input_text","text":"hi"}],"created_at":1_700_000_123})).created_at,
        Some(1_700_000_123)
    );
}

#[test]
fn unknown_blocks_attachments_and_scoped_message_image_references() {
    let row = decode(
        "message",
        json!({"role": "assistant", "content": [
            {"type": "output_text", "text": "hello"},
            {"type": "brand_new_block", "payload": {"x": 1}},
            {"type": "input_image", "image_url": "https://x/a.png"},
            {"type": "input_audio"},
            {"type": "input_video"},
        ]}),
    );
    let act = row.activity.unwrap();
    assert_eq!(
        (act.title.as_str(), act.details[0].title.as_str()),
        ("Message content", "brand new block")
    );
    let kinds: Vec<&str> = row
        .attachments
        .iter()
        .map(|part| part.kind.as_str())
        .collect();
    assert_eq!(kinds, ["image", "audio", "video"]);

    let image = "data:image/png;base64,aW1hZ2U=";
    let scoped = decode(
        "message",
        json!({"role": "user", "content": [
            {"type":"input_text","text":"here"},
            {"type":"input_image","hidden":true,"image_url":image},
            {"type":"input_image","file_id":"","image_url":image},
            {"type":"input_image","image_url":image,"file_id":"file_a"},
            {"type":"input_audio","data":"bytes"}
        ]}),
    );
    let refs: Vec<Option<&str>> = scoped
        .attachments
        .iter()
        .map(|a| a.reference.as_deref())
        .collect();
    assert_eq!(
        refs,
        [Some("message-image/item-message/2"), Some("file_a"), None]
    );
    assert!(!format!("{scoped:?}").contains("aW1hZ2U="));
}
