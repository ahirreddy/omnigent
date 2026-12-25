//! Usage: decoding, date windows, breakdowns and formatting.

use super::super::json::opt_f64;
use super::super::test_support::{core_ok, json_str, run};
use super::{
    ModelCost, day_seconds, format_cost_usd, seconds, usage_window, utc_day, window_start,
};

const REPORT: &str = r#"{"object":"usage_report","cost_today":1.0,"daily_costs":[{"day":"2026-10-01","cost_usd":2.0},{"day":"2026-11-03","cost_usd":0.5},{"day":"2026-11-04","cost_usd":1.0}],"sessions":[{"id":"s1","created_at":1793700000,"updated_at":1793750000,"title":"Fix","cost_usd":1.25,"models":{"opus":0.25,"sonnet":1.0},"harness":"claude-code"},{"id":"s2","created_at":1790000000,"updated_at":1790000000,"title":"","cost_usd":2.0,"models":{},"harness":null}]}"#;

fn close(left: f64, right: f64) -> bool {
    (left - right).abs() < 1e-9
}

#[test]
fn usage_report_windows_dates_and_field_helpers() {
    let report = run(core_ok("/v1/usage", REPORT).usage_report()).unwrap();
    let top = ModelCost {
        model: "sonnet".into(),
        cost_usd: 1.0,
    };
    assert_eq!(report.sessions[0].models[0], top);
    assert_eq!(report.sessions[1].title, None);

    let all = usage_window(&report, None, None);
    assert!(close(all.total_cost_usd, 3.5) && all.sessions.len() == 2);
    assert_eq!(all.by_harness[0].name, "Unknown");
    assert_eq!(all.by_model[0].name, "sonnet");

    let recent = usage_window(&report, Some("2026-11-03"), Some("2026-11-04"));
    assert!(close(recent.total_cost_usd, 1.5));
    assert_eq!((recent.daily_costs.len(), recent.sessions.len()), (2, 1));
    let single = usage_window(&report, Some("2026-09-21"), Some("2026-09-21"));
    assert!(close(single.total_cost_usd, 2.0));

    assert_eq!(
        [0, 951_825_600, -1].map(utc_day),
        ["1970-01-01", "2000-02-29", "1969-12-31"]
    );
    assert_eq!(utc_day(i64::MAX), "292277026596-12-04");
    assert_eq!(window_start(7, 1_793_865_600), "2026-10-30");
    assert_eq!(window_start(u32::MAX, i64::MIN), utc_day(i64::MIN));
    assert_eq!(day_seconds("1970-01-02"), Some(86_400));
    for bad in ["9223372036854775807-01-01", "2026-13-01", "2026-01-32", ""] {
        assert_eq!(day_seconds(bad), None, "{bad}");
    }
    assert_eq!(
        [0.0, 0.004, 12.345].map(format_cost_usd),
        ["$0.00", "<$0.01", "$12.35"]
    );

    let object = json_str(r#"{"a":null}"#);
    let map = object.as_object().unwrap();
    assert_eq!(
        (opt_f64(map, "a"), opt_f64(map, "missing")),
        (Ok(None), Ok(None))
    );
    assert_eq!((seconds(map, "a"), seconds(map, "missing")), (Ok(0), Ok(0)));
}
