//! Execution logs read a session's items oldest first, a page at a time.

use crate::client::test_support::prelude::*;

#[test]
fn raw_session_items_paginate_oldest_first() {
    let path = "/v1/sessions/conv_a/items";
    let c = core_queue_ok(
        "GET",
        path,
        [
            r#"{"data":[{"id":"item_1","type":"message","role":"user"},{"type":"reasoning"}],"has_more":true,"last_id":"item_2"}"#,
            r#"{"data":[],"has_more":false,"last_id":"item_9"}"#,
        ],
    );
    let page = run(c.raw_session_items("conv_a", Some("item_0"))).unwrap();
    let reqs = c.transport().taken();
    let req = reqs.iter().find(|r| path_of(r) == path).unwrap();
    let last = run(c.raw_session_items("conv_a", None)).unwrap();
    assert!(page.items[0].pretty.contains("\n  \"role\": \"user\""));
    eqs! {
        (page.next.as_deref(), page.items[0].id.as_deref(), page.items[1].id.as_deref(), page.items[1].compact.as_str()) => (Some("item_2"), Some("item_1"), None, r#"{"type":"reasoning"}"#);
        (query_value(req, "order").as_deref(), query_value(req, "after").as_deref(), last.items.len(), last.next) => (Some("asc"), Some("item_0"), 0, None);
    }
}
