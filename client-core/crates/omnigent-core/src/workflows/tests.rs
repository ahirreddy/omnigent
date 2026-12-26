//! Saved workflow decoding and message helpers.

use super::*;
use crate::testing::{asserts, eqs};
use serde_json::{Value, json};

const WORKFLOW_ID: &str = "0123456789abcdef0123456789abcdef";

fn val(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}

fn fixture(name: &str) -> Value {
    let full = format!(
        "{}/../../fixtures/workflows/{name}.json",
        env!("CARGO_MANIFEST_DIR")
    );
    val(&std::fs::read_to_string(&full).unwrap_or_else(|e| panic!("{full}: {e}")))
}

#[test]
fn decodes_workflow_fixtures_and_pages() {
    let wf = SavedWorkflow::from_value(&fixture("workflow")).unwrap();
    let row = json!({"id": WORKFLOW_ID, "name": "A", "description": "a"});
    asserts! {
        !wf.is_draft; wf.shareable; wf.shared_by().is_none();
        WorkflowPage::from_shared_value(&json!({"data": [&row]})).unwrap().workflows[0].shared_with_me;
    }
    eqs! {
        wf.id.as_str() => WORKFLOW_ID;
        SavedWorkflow::from_value(&json!({"id": WORKFLOW_ID, "name": "T", "description": "", "viewer_role": "viewer", "owner_display_name": "Ada"})).unwrap().shared_by().as_deref() => Some("Ada");
        WorkflowPage::from_owned_value(&json!({"data": [&row], "has_more": true, "last_id": "last"})).unwrap().next_cursor.as_deref() => Some("last");
    }
}
