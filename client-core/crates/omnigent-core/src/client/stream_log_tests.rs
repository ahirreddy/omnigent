//! Per-session bounded stream log retention.

use serde_json::{Value, json};

use super::{MAX_BYTES, MAX_EVENTS};
use crate::client::test_support::{RouteTransport, connected};

#[test]
fn stream_log_orders_filters_and_clears_per_session() {
    let core = connected(RouteTransport::local());
    assert_eq!(core.stream_log("conv_a", None), []);
    core.record_stream_log("conv_a", &json!({"type":"response.created"}), 1_000);
    core.record_stream_log(
        "conv_a",
        &json!({"type":"response.output_text.delta","delta":"hi"}),
        1_250,
    );
    core.record_stream_log("conv_b", &json!({"type":"session.status"}), 1_300);

    let log = core.stream_log("conv_a", None);
    assert_eq!(
        (log.len(), log[0].index, log[0].received_at_ms),
        (2, 0, 1_000)
    );
    let compact: Value = serde_json::from_str(&log[1].compact).unwrap();
    assert_eq!(
        compact,
        json!({"type":"response.output_text.delta","delta":"hi"})
    );
    assert!(!log[1].compact.contains('\n') && log[1].pretty.contains("\n  \"delta\": \"hi\""));
    assert_eq!(
        core.stream_log("conv_a", Some(0))
            .iter()
            .map(|e| e.index)
            .collect::<Vec<_>>(),
        [1]
    );
    assert_eq!(core.stream_log("conv_a", Some(1)), []);

    core.clear_stream_log("conv_a");
    assert_eq!(core.stream_log("conv_a", None), []);
    assert_eq!(core.stream_log("conv_b", None).len(), 1);
}

#[test]
fn stream_log_evicts_oldest_events_past_count_and_byte_limits() {
    let core = connected(RouteTransport::local());
    for index in 0..MAX_EVENTS + 3 {
        core.record_stream_log("conv_a", &json!({"n": index}), 0);
    }
    let log = core.stream_log("conv_a", None);
    assert_eq!((log.len(), log[0].index), (MAX_EVENTS, 3));

    let large = "x".repeat(MAX_BYTES / 2);
    for _ in 0..3 {
        core.record_stream_log("conv_b", &json!({"output": large}), 0);
    }
    let log = core.stream_log("conv_b", None);
    assert_eq!((log.len(), log[0].index), (1, 2));

    let huge = "y".repeat(MAX_BYTES + 1);
    core.record_stream_log("conv_c", &json!({"output": huge}), 0);
    assert_eq!(core.stream_log("conv_c", None).len(), 1);
}
