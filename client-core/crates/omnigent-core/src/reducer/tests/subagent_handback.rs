//! Subagent handback report projection and delivery-receipt hiding tests.

use omnigent_protocol::{ConversationItem, FromWire};
use serde_json::{Value, json};

use super::{Harness, assistant};
use crate::reconcile::history_rows;
use crate::reducer::{ActivityKind, Row, RowRole};

const SESSION: &str = "child";
const DELIVERED: &str = r#"{"success":true,"message":"Report delivered."}"#;

fn handback(id: &str, call: &str, arguments: &Value) -> Value {
    json!({
        "id": id, "type": "function_call", "name": "SubagentHandback", "call_id": call,
        "arguments": arguments.to_string(), "response_id": "r1", "status": "completed",
    })
}

fn result(id: &str, call: &str) -> Value {
    json!({
        "id": id, "type": "function_call_output", "call_id": call, "output": DELIVERED,
        "response_id": "r1", "status": "completed",
    })
}

fn items(values: &[Value]) -> Vec<ConversationItem> {
    values
        .iter()
        .map(|value| ConversationItem::from_value(value.clone()).expect("item decodes"))
        .collect()
}

fn shown(rows: &[Row]) -> Vec<(RowRole, Option<ActivityKind>, &str)> {
    rows.iter()
        .map(|row| (row.role, row.activity_kind(), row.text.as_str()))
        .collect()
}

#[test]
fn handback_history_promotes_valid_reports_and_leaves_other_calls_as_tools() {
    let rows = history_rows(&items(&[
        handback("fc_c2", "c2", &json!({"message": "**Audit** done."})),
        result("out_c2", "c2"),
    ]))
    .expect("projects");
    assert_eq!(
        shown(&rows),
        [(RowRole::Assistant, None, "**Audit** done.")]
    );
    assert!(rows[0].is_handback_report());

    for arguments in [json!({"message": "  "}), json!({}), json!({"message": 3})] {
        let rows = history_rows(&items(&[
            handback("fc_c1", "c1", &arguments),
            result("out_c1", "c1"),
        ]))
        .expect("projects");
        let kinds: Vec<_> = rows.iter().map(Row::activity_kind).collect();
        assert_eq!(
            kinds,
            [Some(ActivityKind::ToolCall), Some(ActivityKind::ToolResult)]
        );
    }

    let mut send_msg = handback("fc_c4", "c4", &json!({"message": "hello"}));
    send_msg["name"] = json!("SendMessage");
    let rows = history_rows(&items(&[send_msg, result("out_c4", "c4")])).expect("projects");
    assert!(rows.iter().all(|row| row.role == RowRole::Tool) && rows.len() == 2);
}

#[test]
fn streamed_handback_hides_receipt_regardless_of_arrival_order() {
    let call_evt = json!({
        "type": "response.output_item.done", "response_id": "r1",
        "item": handback("fc_c2", "c2", &json!({"message": "All checks pass."})),
    });
    let delta_evt = json!({
        "type": "response.function_call_output.delta", "call_id": "c2", "delta": "Report",
    });
    let res_evt = json!({
        "type": "response.output_item.done", "response_id": "r1", "item": result("out_c2", "c2"),
    });

    for sequence in [
        vec![call_evt.clone(), delta_evt.clone(), res_evt.clone()],
        vec![delta_evt, res_evt, call_evt],
    ] {
        let mut harness = Harness::new(SESSION);
        harness.send(json!({"type": "response.in_progress", "response_id": "r1"}));
        harness.send_all(&sequence);
        assert_eq!(
            shown(&harness.snapshot().rows),
            [(RowRole::Assistant, None, "All checks pass.")]
        );
    }
}

#[test]
fn prepended_older_handback_hides_already_shown_and_duplicate_receipts() {
    let mut rows = vec![assistant("a0", "Starting.")];
    rows.extend(history_rows(&items(&[result("out_c2", "c2")])).expect("projects"));
    let mut harness = Harness::with_rows(SESSION, rows);

    let older = history_rows(&items(&[handback(
        "fc_c2",
        "c2",
        &json!({"message": "Report."}),
    )]))
    .expect("projects");
    let changes = harness.reducer.prepend_history(older);
    harness.check(&changes);
    assert_eq!(
        shown(&harness.snapshot().rows),
        [
            (RowRole::Assistant, None, "Report."),
            (RowRole::Assistant, None, "Starting."),
        ]
    );

    let mut earlier = vec![assistant("before", "Before.")];
    earlier.extend(history_rows(&items(&[result("retry", "c2")])).expect("projects"));
    let changes = harness.reducer.prepend_history(earlier);
    harness.check(&changes);
    assert_eq!(harness.ids(), ["before", "fc_c2", "a0"]);
}
