//! Transcript export: metadata first, then every page of items in order.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::SessionError;
use super::test_support::{Reply, RouteTransport, connected, query_value};

#[test]
fn export_writes_meta_then_every_page_in_order() {
    let transport = RouteTransport::local();
    transport.ok("/v1/sessions/conv_a", r#"{"id":"conv_a","title":"T"}"#);
    transport.enqueue(
        "GET",
        "/v1/sessions/conv_a/items",
        vec![
            Reply::json(
                200,
                r#"{"data":[{"id":"i1","type":"message"}],"has_more":true,"last_id":"i1"}"#,
            ),
            Reply::json(
                200,
                r#"{"data":[{"id":"i2","type":"message"}],"has_more":false}"#,
            ),
        ],
    );
    let core = connected(transport);
    let text = block_on(core.export_transcript("conv_a")).unwrap();
    let lines: Vec<Value> = text
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    assert_eq!(
        lines,
        [
            json!({"record_type": "session_meta", "id": "conv_a", "title": "T"}),
            json!({"record_type": "item", "id": "i1", "type": "message"}),
            json!({"record_type": "item", "id": "i2", "type": "message"}),
        ]
    );
    assert!(text.ends_with('\n'));
    let pages: Vec<_> = core
        .transport()
        .taken()
        .into_iter()
        .filter(|r| r.url.contains("/items"))
        .collect();
    assert_eq!(
        (
            query_value(&pages[0], "order").as_deref(),
            query_value(&pages[0], "after")
        ),
        (Some("asc"), None)
    );
    assert_eq!(query_value(&pages[1], "after").as_deref(), Some("i1"));
}

#[test]
fn export_rejects_cursor_cycles_and_malformed_records() {
    let page = |last: &str| {
        Reply::json(
            200,
            format!(
                r#"{{"data":[{{"id":"{last}","type":"message"}}],"has_more":true,"last_id":"{last}"}}"#
            ),
        )
    };
    let transport = RouteTransport::local();
    transport.ok("/v1/sessions/conv_a", r#"{"id":"conv_a"}"#);
    transport.enqueue(
        "GET",
        "/v1/sessions/conv_a/items",
        vec![page("i1"), page("i2"), page("i1")],
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.export_transcript("conv_a")),
        Err(SessionError::InvalidPagination)
    );
    assert!(matches!(
        super::export::record("item", json!(5), "/v1/x"),
        Err(SessionError::MalformedResponse { detail }) if detail == "/v1/x: not an object"
    ));
}
