//! Execution logs read a session's items oldest first, a page at a time.

use crate::client::test_support::{RouteTransport, connected, path_of, query_value, run};

#[test]
fn raw_session_items_paginate_oldest_first() {
    let path = "/v1/sessions/conv_a/items";
    let p1 = r#"{"data":[{"id":"item_1","type":"message","role":"user"},{"type":"reasoning"}],"has_more":true,"last_id":"item_2"}"#;
    let p2 = r#"{"data":[],"has_more":false,"last_id":"item_9"}"#;
    let core = connected(RouteTransport::local());
    core.transport().queue_ok("GET", path, [p1, p2]);

    let page = run(core.raw_session_items("conv_a", Some("item_0"))).unwrap();
    assert_eq!(page.next.as_deref(), Some("item_2"));
    assert_eq!(page.items[0].id.as_deref(), Some("item_1"));
    assert_eq!(page.items[1].id, None);
    assert_eq!(page.items[1].compact, r#"{"type":"reasoning"}"#);
    assert!(page.items[0].pretty.contains("\n  \"role\": \"user\""));

    let reqs = core.transport().taken();
    let req = reqs.iter().find(|r| path_of(r) == path).unwrap();
    assert_eq!(query_value(req, "order").as_deref(), Some("asc"));
    assert_eq!(query_value(req, "after").as_deref(), Some("item_0"));

    let last = run(core.raw_session_items("conv_a", None)).unwrap();
    assert_eq!((last.items.len(), last.next), (0, None));
}
