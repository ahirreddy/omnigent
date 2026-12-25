//! Sidebar Inbox unread count and automation failure decoding.

use super::super::test_support::prelude::*;
use super::{AgentInboxUnread, AutomationFailurePage};

#[test]
fn decodes_unread_counts_and_failures() {
    let unread = AgentInboxUnread::from_value(
        &json!({"data": [], "unread_count": 100, "unread_count_capped": true}),
    )
    .unwrap();
    let page = AutomationFailurePage::from_value(&json_str(r#"{"data":[{"task_id":"t1","run_id":"r1"},{"task_id":"t2","run_id":"r2"}],"next_cursor":"5:t2"}"#)).unwrap();
    let c = core_ok(
        "/v1/scheduled-tasks/inbox",
        r#"{"data":[],"next_cursor":null}"#,
    );
    let c2 = core_ok(
        "/v1/inbox/items",
        r#"{"data":[],"unread_count":7,"unread_count_capped":false}"#,
    );
    asserts! {
        unread.unread_count == 100 && unread.unread_count_capped;
        AgentInboxUnread::from_value(&json!({"data": []})).is_err();
    }
    eqs! {
        (page.failures.len(), page.next_cursor.as_deref(), run(c.automation_failures(Some("5:t2"))).unwrap().failures.len()) => (2, Some("5:t2"), 0);
        run(c2.agent_inbox_unread()).unwrap().unread_count => 7;
    }
}
