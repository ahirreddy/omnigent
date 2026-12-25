//! Usage: decoding, date windows, breakdowns and formatting.

use super::super::json::Obj;
use super::{
    ModelCost, day_seconds, format_cost_usd, seconds, usage_window, utc_day, window_start,
};
use crate::client::test_support::prelude::*;
const REPORT: &str = r#"{"object":"usage_report","cost_today":1.0,"daily_costs":[{"day":"2026-10-01","cost_usd":2.0},{"day":"2026-11-03","cost_usd":0.5},{"day":"2026-11-04","cost_usd":1.0}],"sessions":[{"id":"s1","created_at":1793700000,"updated_at":1793750000,"title":"Fix","cost_usd":1.25,"models":{"opus":0.25,"sonnet":1.0},"harness":"claude-code"},{"id":"s2","created_at":1790000000,"updated_at":1790000000,"title":"","cost_usd":2.0,"models":{},"harness":null}]}"#;
fn close(a: f64, b: f64) -> bool {
    (a - b).abs() < 1e-9
}

#[test]
fn usage_report_windows_dates_and_field_helpers() {
    let report = run(core_ok("/v1/usage", REPORT).usage_report()).unwrap();
    let (all, recent, single) = (
        usage_window(&report, None, None),
        usage_window(&report, Some("2026-11-03"), Some("2026-11-04")),
        usage_window(&report, Some("2026-09-21"), Some("2026-09-21")),
    );
    for bad in ["9223372036854775807-01-01", "2026-13-01", "2026-01-32", ""] {
        assert_eq!(day_seconds(bad), None, "{bad}");
    }
    let object = json!({"a": null});
    let map = object.as_object().unwrap();
    asserts! { close(all.total_cost_usd, 3.5); close(recent.total_cost_usd, 1.5); close(single.total_cost_usd, 2.0); }
    eqs! {
        (&report.sessions[0].models[0], report.sessions[1].title.as_deref()) => (&ModelCost { model: "sonnet".into(), cost_usd: 1.0 }, None);
        (all.sessions.len(), all.by_harness[0].name.as_str(), all.by_model[0].name.as_str(), recent.daily_costs.len(), recent.sessions.len()) => (2, "Unknown", "sonnet", 2, 1);
        ([0, 951_825_600, -1].map(utc_day), utc_day(i64::MAX).as_str(), day_seconds("1970-01-02")) => (["1970-01-01", "2000-02-29", "1969-12-31"].map(String::from), "292277026596-12-04", Some(86_400));
        (window_start(7, 1_793_865_600).as_str(), window_start(u32::MAX, i64::MIN)) => ("2026-10-30", utc_day(i64::MIN));
        ([0.0, 0.004, 12.345].map(format_cost_usd), Obj(map).opt_f64("a"), Obj(map).opt_f64("missing"), seconds(map, "a"), seconds(map, "missing")) => (["$0.00", "<$0.01", "$12.35"].map(String::from), Ok(None), Ok(None), Ok(0), Ok(0));
    }
}
