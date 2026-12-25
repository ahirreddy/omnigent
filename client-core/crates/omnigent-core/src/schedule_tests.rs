//! Schedules, ported from `web/src/lib/scheduleBuilder.test.ts` and `scheduleText.test.ts`.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;

fn model(preset: SchedulePreset) -> ScheduleModel {
    ScheduleModel {
        preset,
        hour: 8,
        minute: 30,
        ..ScheduleModel::default()
    }
}
fn minutes(interval: u16) -> ScheduleModel {
    ScheduleModel {
        frequency: ScheduleFrequency::Minutely,
        interval,
        ..model(SchedulePreset::Custom)
    }
}

#[test]
fn presets_custom_minutes_and_rules_round_trip() {
    for (p, want) in [
        (SchedulePreset::Hourly, "FREQ=HOURLY;BYMINUTE=30"),
        (SchedulePreset::Daily, "FREQ=DAILY;BYHOUR=8;BYMINUTE=30"),
        (
            SchedulePreset::Weekdays,
            "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=30",
        ),
    ] {
        let built = build_rrule(&model(p));
        let parsed = parse_rrule(&built).unwrap();
        assert_eq!(
            (built.as_str(), parsed.preset, parsed.minute),
            (want, p, 30)
        );
    }
    let mut wk = model(SchedulePreset::Weekly);
    wk.weekdays = vec![Weekday::Friday, Weekday::Monday, Weekday::Friday];
    assert_eq!(
        build_rrule(&wk),
        "FREQ=WEEKLY;BYDAY=MO,FR;BYHOUR=8;BYMINUTE=30"
    );
    let mut c = model(SchedulePreset::Custom);
    (c.frequency, c.interval, c.month_days, c.month) =
        (ScheduleFrequency::Yearly, 3, vec![15, 1], 3);
    assert_eq!(
        build_rrule(&c),
        "FREQ=YEARLY;INTERVAL=3;BYMONTH=3;BYMONTHDAY=1,15;BYHOUR=8;BYMINUTE=30"
    );
    for interval in [10, MAX_MINUTE_INTERVAL] {
        let p = parse_rrule(&build_rrule(&minutes(interval))).unwrap();
        let ended = ScheduleModel {
            end: ScheduleEnd::Until(1_830_297_599),
            ..p
        };
        assert_eq!(parse_rrule(&build_rrule(&ended)), Some(ended));
    }
    assert_eq!(
        build_rrule(&minutes(u16::MAX)),
        format!("FREQ=MINUTELY;INTERVAL={MAX_MINUTE_INTERVAL}")
    );
    assert_eq!(
        (format_until(0).as_str(), parse_until("20000229T120000Z")),
        ("19700101T000000Z", Some(951_825_600))
    );
    for bad in [
        "",
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;COUNT=1",
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;COUNT=3;UNTIL=20261231T235959Z",
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;UNTIL=20260230T000000Z",
    ] {
        assert_eq!(parse_rrule(bad), None, "{bad}");
    }
    for rule in ["FREQ=DAILY;BYHOUR=8", "FREQ=MINUTELY;INTERVAL=5"] {
        let p = parse_rrule(rule).unwrap();
        assert_eq!(
            (p.frequency, build_rrule(&p).as_str()),
            (ScheduleFrequency::Rule, rule)
        );
    }
    let stored = parse_rrule(" rrule:count=3;freq=daily;byhour=9;byminute=0 ").unwrap();
    assert_eq!(
        (stored.preset, stored.end),
        (SchedulePreset::Daily, ScheduleEnd::Count(3))
    );
    assert_eq!(validate_rule_text(" rrule:freq=daily;byhour=9,17 "), None);
    for (rule, words) in [
        ("  ", "Enter a recurrence rule"),
        ("FREQ=DAILY;COUNT=3", "under Ends"),
        ("FREQ=FORTNIGHTLY", "Include a FREQ"),
    ] {
        assert!(validate_rule_text(rule).unwrap().contains(words), "{rule}");
    }
    assert_eq!(normalize_rule_text(" Rrule:freq=daily "), "FREQ=DAILY");
    let wd = ScheduleModel {
        end: ScheduleEnd::Count(4),
        ..model(SchedulePreset::Weekdays)
    };
    assert_eq!(
        recurring_rule(&wd),
        "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=30"
    );
}

#[test]
fn schedule_limits_descriptions_and_timestamps() {
    let now = 1_793_865_600;
    let mut daily = model(SchedulePreset::Daily);
    let check = |m: &ScheduleModel, past| validate_schedule(m, now, past, ScheduleLimits::SAVED);
    assert_eq!(check(&daily, false), None);
    daily.end = ScheduleEnd::Until(now - 1);
    assert!(check(&daily, false).is_some() && check(&daily, true).is_none());
    assert!(!needs_anchored_scheduling(&daily) && needs_anchored_scheduling(&minutes(10)));
    let lim = |sub, open, sbx| ScheduleLimits {
        subhour_supported: sub,
        opens_new_sandbox: open,
        new_sandbox_subhour_supported: sbx,
    };
    assert_eq!(
        minimum_schedule_interval(ScheduleFrequency::Minutely, lim(true, false, false)),
        10
    );
    assert_eq!(
        minimum_schedule_interval(ScheduleFrequency::Minutely, lim(true, true, false)),
        60
    );
    for (mins, sub, open, sbx, ok) in [
        (10, true, true, true, true),
        (9, true, false, false, false),
        (30, true, true, false, false),
        (60, false, true, false, true),
    ] {
        assert_eq!(
            validate_schedule(&minutes(mins), 0, false, lim(sub, open, sbx)).is_none(),
            ok
        );
    }
    for (rule, want) in [
        (
            "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=0",
            "Weekdays at 8:00 AM",
        ),
        ("FREQ=HOURLY;INTERVAL=2;BYMINUTE=15", "Every 2 hours at :15"),
        (
            "FREQ=MONTHLY;BYMONTHDAY=1,2,23;BYHOUR=12;BYMINUTE=5",
            "Monthly on the 1st, 2nd, and 23rd at 12:05 PM",
        ),
        (
            "RRULE:FREQ=MINUTELY;INTERVAL=10;COUNT=3",
            "Every 10 minutes",
        ),
        (
            "FREQ=MONTHLY;BYDAY=1MO;BYHOUR=9;BYMINUTE=0",
            "FREQ=MONTHLY;BYDAY=1MO;BYHOUR=9;BYMINUTE=0",
        ),
    ] {
        assert_eq!(describe_schedule(rule), want, "{rule}");
    }
    let rem = "FREQ=YEARLY;BYMONTH=11;BYMONTHDAY=12;BYHOUR=23;BYMINUTE=0;COUNT=1";
    assert_eq!(
        describe_schedule_in(rem, Some("UTC")),
        "Once on November 12 at 11:00 PM UTC"
    );
    assert_eq!(
        describe_schedule_in(&format!("RRULE:{rem}"), Some("Asia/Tokyo")),
        "Once on November 12 at 11:00 PM (Asia/Tokyo)"
    );
    let (t, max_d) = (1_000_000, i64::MAX / 86_400);
    for (next, cur, want) in [
        (t - 5, t, "soon"),
        (t + 60, t, "in 1 min"),
        (t + 3 * 86_400, t, "in 3 days"),
    ] {
        assert_eq!(format_next_run(next, cur), want);
    }
    assert_eq!(format_next_run(i64::MAX, -1), format!("in {max_d} days"));
    assert_eq!(
        parse_iso8601("2026-11-05T03:00:00.250-05:00"),
        Some(1_793_865_600)
    );
    assert_eq!(
        parse_iso8601("2000-02-29T12:00:00+05:30"),
        Some(951_805_800)
    );
    for ts in [
        "2026-13-01T00:00:00Z",
        "2026-01-01T00:00:00+24:00",
        "2026-01-01T00:00:00",
    ] {
        assert_eq!(parse_iso8601(ts), None, "{ts}");
    }
}
