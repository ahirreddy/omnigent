//! Execution logs read a session's items oldest first, a page at a time.

use futures::executor::block_on;

use crate::client::test_support::{Reply, RouteTransport, connected, path_of, query_value};

#[test]
fn raw_session_items_paginate_oldest_first() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        "/v1/sessions/conv_a/items",
        vec![
            Reply::json(200, r#"{"data":[{"id":"item_1","type":"message","role":"user"},{"type":"reasoning"}],"has_more":true,"last_id":"item_2"}"#),
            Reply::json(200, r#"{"data":[],"has_more":false,"last_id":"item_9"}"#),
        ],
    );
    let core = connected(transport);
    let page = block_on(core.raw_session_items("conv_a", Some("item_0"))).unwrap();
    assert_eq!(page.next.as_deref(), Some("item_2"));
    assert_eq!(
        (page.items[0].id.as_deref(), page.items[1].id.as_deref()),
        (Some("item_1"), None)
    );
    assert_eq!(page.items[1].compact, r#"{"type":"reasoning"}"#);
    assert!(page.items[0].pretty.contains("\n  \"role\": \"user\""));
    let requests = core.transport().taken();
    let req = requests
        .iter()
        .find(|r| path_of(r) == "/v1/sessions/conv_a/items")
        .unwrap();
    assert_eq!(
        (
            query_value(req, "order").as_deref(),
            query_value(req, "after").as_deref()
        ),
        (Some("asc"), Some("item_0"))
    );

    let last = block_on(core.raw_session_items("conv_a", None)).unwrap();
    assert!(last.items.is_empty() && last.next.is_none());
}
