//! Per-session bounded stream log retention.

use serde_json::json;

use super::{MAX_BYTES, MAX_EVENTS};
use crate::client::test_support::{RouteTransport, connected, json_str};

#[test]
fn stream_log_orders_filters_clears_and_evicts() {
    let c = connected(RouteTransport::local());
    assert_eq!(c.stream_log("conv_a", None), []);
    c.record_stream_log("conv_a", &json!({"type":"response.created"}), 1_000);
    let delta = json!({"type":"response.output_text.delta","delta":"hi"});
    c.record_stream_log("conv_a", &delta, 1_250);
    c.record_stream_log("conv_b", &json!({"type":"session.status"}), 1_300);
    let log = c.stream_log("conv_a", None);
    assert!(log.len() == 2 && log[0].index == 0 && log[0].received_at_ms == 1_000);
    assert!(json_str(&log[1].compact) == delta && !log[1].compact.contains('\n'));
    assert!(log[1].pretty.contains("\n  \"delta\": \"hi\""));
    let filtered = c.stream_log("conv_a", Some(0));
    assert!(filtered.len() == 1 && filtered[0].index == 1);
    assert_eq!(c.stream_log("conv_a", Some(1)), []);
    c.clear_stream_log("conv_a");
    assert_eq!(c.stream_log("conv_a", None), []);
    assert_eq!(c.stream_log("conv_b", None).len(), 1);

    let c = connected(RouteTransport::local());
    for index in 0..MAX_EVENTS + 3 {
        c.record_stream_log("conv_a", &json!({"n": index}), 0);
    }
    let log = c.stream_log("conv_a", None);
    assert!(log.len() == MAX_EVENTS && log[0].index == 3);
    let large = "x".repeat(MAX_BYTES / 2);
    for _ in 0..3 {
        c.record_stream_log("conv_b", &json!({"output": large}), 0);
    }
    let log = c.stream_log("conv_b", None);
    assert!(log.len() == 1 && log[0].index == 2);
    let huge = "y".repeat(MAX_BYTES + 1);
    c.record_stream_log("conv_c", &json!({"output": huge}), 0);
    assert_eq!(c.stream_log("conv_c", None).len(), 1);
}
