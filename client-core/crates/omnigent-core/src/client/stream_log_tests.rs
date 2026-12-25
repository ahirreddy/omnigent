//! Per-session bounded stream log retention.

use super::{MAX_BYTES, MAX_EVENTS};
use crate::client::test_support::prelude::*;

#[test]
fn stream_log_orders_filters_clears_and_evicts() {
    let c = core_local();
    let empty = c.stream_log("conv_a", None);
    let delta = json!({"type": "response.output_text.delta", "delta": "hi"});
    c.record_stream_log("conv_a", &json!({"type": "response.created"}), 1_000);
    c.record_stream_log("conv_a", &delta, 1_250);
    c.record_stream_log("conv_b", &json!({"type": "session.status"}), 1_300);
    let (log, filtered, none) = (
        c.stream_log("conv_a", None),
        c.stream_log("conv_a", Some(0)),
        c.stream_log("conv_a", Some(1)),
    );
    c.clear_stream_log("conv_a");
    let c2 = core_local();
    for i in 0..MAX_EVENTS + 3 {
        c2.record_stream_log("conv_a", &json!({"n": i}), 0);
    }
    let large = "x".repeat(MAX_BYTES / 2);
    for _ in 0..3 {
        c2.record_stream_log("conv_b", &json!({"output": large}), 0);
    }
    c2.record_stream_log("conv_c", &json!({"output": "y".repeat(MAX_BYTES + 1)}), 0);
    let (la, lb) = (c2.stream_log("conv_a", None), c2.stream_log("conv_b", None));
    asserts! { !log[1].compact.contains('\n'); log[1].pretty.contains("\n  \"delta\": \"hi\""); }
    eqs! {
        (empty.len(), log.len(), log[0].index, log[0].received_at_ms, json_str(&log[1].compact)) => (0, 2, 0, 1_000, delta);
        (filtered.len(), filtered[0].index, none.len(), c.stream_log("conv_a", None).len(), c.stream_log("conv_b", None).len()) => (1, 1, 0, 0, 1);
        (la.len(), la[0].index, lb.len(), lb[0].index, c2.stream_log("conv_c", None).len()) => (MAX_EVENTS, 3, 1, 2, 1);
    }
}
