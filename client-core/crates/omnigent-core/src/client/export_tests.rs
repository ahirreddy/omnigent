//! Transcript export: metadata first, then every page of items in order.

use super::SessionError;
use super::test_support::{core_ok, json_str, query_value, run};

#[test]
fn export_orders_pages_and_rejects_cycles_and_non_objects() {
    let items = "/v1/sessions/conv_a/items";
    let p1 = r#"{"data":[{"id":"i1","type":"message"}],"has_more":true,"last_id":"i1"}"#;
    let p2 = r#"{"data":[{"id":"i2","type":"message"}],"has_more":false}"#;
    let core = core_ok("/v1/sessions/conv_a", r#"{"id":"conv_a","title":"T"}"#);
    core.transport().queue_ok("GET", items, [p1, p2]);

    let text = run(core.export_transcript("conv_a")).unwrap();
    let lines: Vec<_> = text.lines().map(json_str).collect();
    let m = json_str(r#"{"record_type":"session_meta","id":"conv_a","title":"T"}"#);
    let i1 = json_str(r#"{"record_type":"item","id":"i1","type":"message"}"#);
    let i2 = json_str(r#"{"record_type":"item","id":"i2","type":"message"}"#);
    assert_eq!(lines, [m, i1, i2]);
    assert!(text.ends_with('\n'));

    let reqs = core.transport().taken();
    let pages: Vec<_> = reqs.iter().filter(|r| r.url.contains("/items")).collect();
    assert_eq!(query_value(pages[0], "order").as_deref(), Some("asc"));
    assert_eq!(query_value(pages[0], "after"), None);
    assert_eq!(query_value(pages[1], "after").as_deref(), Some("i1"));

    let pg = |id: &str| {
        format!(r#"{{"data":[{{"id":"{id}","type":"message"}}],"has_more":true,"last_id":"{id}"}}"#)
    };
    core.transport()
        .queue_ok("GET", items, [pg("i1"), pg("i2"), pg("i1")]);
    assert_eq!(
        run(core.export_transcript("conv_a")),
        Err(SessionError::InvalidPagination)
    );
    let bad = super::export::record("item", json_str("5"), "/v1/x");
    assert!(
        matches!(bad, Err(SessionError::MalformedResponse { detail }) if detail == "/v1/x: not an object")
    );
}
