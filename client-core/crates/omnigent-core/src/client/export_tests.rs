//! Transcript export: metadata first, then every page of items in order.

use crate::client::test_support::prelude::*;

#[test]
fn export_orders_pages_and_rejects_cycles_and_non_objects() {
    let items = "/v1/sessions/conv_a/items";
    let c = core_ok("/v1/sessions/conv_a", r#"{"id":"conv_a","title":"T"}"#);
    c.transport().queue_ok(
        "GET",
        items,
        [
            r#"{"data":[{"id":"i1","type":"message"}],"has_more":true,"last_id":"i1"}"#,
            r#"{"data":[{"id":"i2","type":"message"}],"has_more":false}"#,
        ],
    );
    let text = run(c.export_transcript("conv_a")).unwrap();
    let reqs = c.transport().taken();
    let pages: Vec<_> = reqs.iter().filter(|r| r.url.contains("/items")).collect();
    let pg = |id: &str| {
        format!(r#"{{"data":[{{"id":"{id}","type":"message"}}],"has_more":true,"last_id":"{id}"}}"#)
    };
    c.transport()
        .queue_ok("GET", items, [pg("i1"), pg("i2"), pg("i1")]);
    assert!(text.ends_with('\n'));
    chk! { super::export::record("item", json!(5), "/v1/x") => Err(SessionError::MalformedResponse { detail }) if detail == "/v1/x: not an object"; }
    eqs! {
        text.lines().map(json_str).collect::<Vec<_>>() => vec![json!({"record_type":"session_meta","id":"conv_a","title":"T"}), json!({"record_type":"item","id":"i1","type":"message"}), json!({"record_type":"item","id":"i2","type":"message"})];
        (query_value(pages[0], "order").as_deref(), query_value(pages[0], "after"), query_value(pages[1], "after").as_deref(), run(c.export_transcript("conv_a"))) => (Some("asc"), None, Some("i1"), Err(SessionError::InvalidPagination));
    }
}
