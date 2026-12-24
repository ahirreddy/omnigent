//! Schedules, ported from `web/src/lib/scheduleBuilder.test.ts` and `scheduleText.test.ts`.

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
fn presets_custom_and_minute_rules_round_trip() {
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
    wk.weekdays.clear();
    assert_eq!(
        build_rrule(&wk),
        "FREQ=WEEKLY;BYDAY=MO;BYHOUR=8;BYMINUTE=30"
    );

    let mut c = model(SchedulePreset::Custom);
    (c.frequency, c.interval, c.month_days, c.month) =
        (ScheduleFrequency::Monthly, 3, vec![15, 1], 3);
    let m_rule = build_rrule(&c);
    assert_eq!(
        m_rule,
        "FREQ=MONTHLY;INTERVAL=3;BYMONTHDAY=1,15;BYHOUR=8;BYMINUTE=30"
    );
    c.frequency = ScheduleFrequency::Yearly;
    let y_rule = build_rrule(&c);
    assert_eq!(
        y_rule,
        "FREQ=YEARLY;INTERVAL=3;BYMONTH=3;BYMONTHDAY=1,15;BYHOUR=8;BYMINUTE=30"
    );
    let md = parse_rrule("FREQ=MONTHLY;BYHOUR=8;BYMINUTE=5;BYMONTHDAY=3,1").unwrap();
    assert_eq!(md.month_days, [1, 3]);
    let wd = parse_rrule("RRULE:FREQ=WEEKLY;BYDAY=FR,MO;BYHOUR=8;BYMINUTE=0").unwrap();
    assert_eq!(wd.weekdays, [Weekday::Monday, Weekday::Friday]);

    for interval in [10, 60, MAX_MINUTE_INTERVAL] {
        let p = parse_rrule(&build_rrule(&minutes(interval))).unwrap();
        assert_eq!(
            (p.frequency, p.interval),
            (ScheduleFrequency::Minutely, interval)
        );
        for end in [ScheduleEnd::Count(3), ScheduleEnd::Until(1_830_297_599)] {
            let ended = ScheduleModel { end, ..p.clone() };
            assert_eq!(parse_rrule(&build_rrule(&ended)), Some(ended));
        }
    }
    let capped = format!("FREQ=MINUTELY;INTERVAL={MAX_MINUTE_INTERVAL}");
    assert_eq!(build_rrule(&minutes(u16::MAX)), capped);
    assert_eq!(format_until(0), "19700101T000000Z");
    assert_eq!(parse_until("20000229T120000Z"), Some(951_825_600));
    assert_eq!(parse_until("2026110xT000000Z"), None);
}

#[test]
fn rules_validation_and_interval_limits() {
    let bad = "\
FREQ=DAILY;BYHOUR=8;BYMINUTE=0;COUNT=1
FREQ=DAILY;BYHOUR=8;BYMINUTE=0;COUNT=3;UNTIL=20261231T235959Z
FREQ=DAILY;BYHOUR=8;BYMINUTE=0;UNTIL=20260230T000000Z
FREQ=DAILY;BYHOUR=8=9;BYMINUTE=0
FREQ=DAILY;BYHOUR=9;BYMINUTE=0;BYHOUR=10
";
    for rule in bad.lines().chain([""]) {
        assert_eq!(parse_rrule(rule), None, "{rule}");
    }
    let text_rules = "\
FREQ=DAILY;BYHOUR=8
FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=9,10,11;BYMINUTE=0
FREQ=DAILY;BYHOUR=8;BYMINUTE=0;BYMONTHDAY=3
FREQ=MINUTELY;INTERVAL=10;BYMINUTE=5
FREQ=MINUTELY;INTERVAL=5";
    for rule in text_rules.lines() {
        let parsed = parse_rrule(rule).unwrap();
        assert_eq!(
            (parsed.frequency, parsed.rule.as_str(), parsed.end),
            (ScheduleFrequency::Rule, rule, ScheduleEnd::Never)
        );
        assert_eq!(build_rrule(&parsed), rule);
    }
    let until = "FREQ=MONTHLY;BYDAY=1MO;BYHOUR=9;BYMINUTE=0;UNTIL=20271231T155959Z";
    assert_eq!(build_rrule(&parse_rrule(until).unwrap()), until);
    let stored = parse_rrule(" rrule:count=3;freq=daily;byhour=9;byminute=0 ").unwrap();
    assert_eq!(
        (stored.preset, stored.end),
        (SchedulePreset::Daily, ScheduleEnd::Count(3))
    );

    assert_eq!(validate_rule_text(" rrule:freq=daily;byhour=9,17 "), None);
    for (rule, words) in [
        ("  ", "Enter a recurrence rule"),
        ("FREQ=DAILY\nBYHOUR=9", "one RRULE line"),
        ("FREQ=DAILY;COUNT=3", "under Ends"),
        ("FREQ=DAILY;DTSTART=20260101", "DTSTART"),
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
#[allow(clippy::too_many_lines, reason = "consolidated table-driven test")]
fn schedule_limits_descriptions_and_timestamps() {
    let now = 1_793_865_600;
    let mut daily = model(SchedulePreset::Daily);
    let check = |m: &ScheduleModel, past| validate_schedule(m, now, past, ScheduleLimits::SAVED);
    assert_eq!(check(&daily, false), None);
    daily.end = ScheduleEnd::Count(1);
    assert!(check(&daily, false).is_some());
    daily.end = ScheduleEnd::Until(now - 1);
    assert!(check(&daily, false).is_some() && check(&daily, true).is_none());
    assert!(!needs_anchored_scheduling(&daily) && needs_anchored_scheduling(&minutes(10)));

    let lim = |sub, open, sbx| ScheduleLimits {
        subhour_supported: sub,
        opens_new_sandbox: open,
        new_sandbox_subhour_supported: sbx,
    };
    for (sub, open, want) in [(true, false, 10), (true, true, 60), (false, false, 60)] {
        assert_eq!(
            minimum_schedule_interval(ScheduleFrequency::Minutely, lim(sub, open, false)),
            want
        );
    }
    for (mins, sub, open, sbx, ok) in [
        (10, true, true, true, true),
        (9, true, false, false, false),
        (30, true, true, false, false),
        (10, false, false, false, false),
        (60, false, true, false, true),
    ] {
        let got = validate_schedule(&minutes(mins), 0, false, lim(sub, open, sbx));
        assert_eq!(got.is_none(), ok);
    }

    let desc_cases = "\
FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=0 => Weekdays at 8:00 AM
FREQ=WEEKLY;BYDAY=SA,SU;BYHOUR=0;BYMINUTE=0 => Weekends at 12:00 AM
FREQ=WEEKLY;BYDAY=MO,FR;BYHOUR=14;BYMINUTE=30 => Weekly on Monday and Friday at 2:30 PM
FREQ=HOURLY;INTERVAL=2;BYMINUTE=15 => Every 2 hours at :15
FREQ=MONTHLY;BYMONTHDAY=1,2,23;BYHOUR=12;BYMINUTE=5 => Monthly on the 1st, 2nd, and 23rd at 12:05 PM
FREQ=YEARLY;INTERVAL=2;BYMONTH=3;BYMONTHDAY=1;BYHOUR=9;BYMINUTE=0 => Every 2 years in March on the 1st at 9:00 AM
RRULE:FREQ=MINUTELY;INTERVAL=10;COUNT=3 => Every 10 minutes
FREQ=MONTHLY;BYDAY=1MO;BYHOUR=9;BYMINUTE=0 => FREQ=MONTHLY;BYDAY=1MO;BYHOUR=9;BYMINUTE=0
FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=SU,MO;BYHOUR=9;BYMINUTE=0 => FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=SU,MO;BYHOUR=9;BYMINUTE=0
FREQ=MINUTELY;INTERVAL=10;BYDAY=MO => FREQ=MINUTELY;INTERVAL=10;BYDAY=MO
FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=4;BYHOUR=9,17;BYMINUTE=0;COUNT=1 => Once: FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=4;BYHOUR=9,17;BYMINUTE=0";
    for line in desc_cases.lines() {
        let (rule, want) = line.split_once(" => ").unwrap();
        assert_eq!(describe_schedule(rule), want, "{rule}");
    }
    let rem = "FREQ=YEARLY;BYMONTH=11;BYMONTHDAY=12;BYHOUR=23;BYMINUTE=0;COUNT=1";
    assert_eq!(
        describe_schedule_in(rem, Some("UTC")),
        "Once on November 12 at 11:00 PM UTC"
    );
    let tokyo = describe_schedule_in(&format!("RRULE:{rem}"), Some("Asia/Tokyo"));
    assert_eq!(tokyo, "Once on November 12 at 11:00 PM (Asia/Tokyo)");
    let once_d = describe_schedule_in("FREQ=DAILY;BYHOUR=9;BYMINUTE=0;COUNT=1", Some("UTC"));
    assert_eq!(once_d, "Once: Every day at 9:00 AM");

    let (t, max_d) = (1_000_000, i64::MAX / 86_400);
    for (next, cur, want) in [
        (t - 5, t, "soon"),
        (t + 60, t, "in 1 min"),
        (t + 59 * 60 + 40, t, "in 1 hour"),
        (t + 3 * 86_400, t, "in 3 days"),
        (i64::MIN, i64::MAX, "soon"),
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
    assert_eq!(
        parse_iso8601("2026-11-01T00:00Z"),
        parse_iso8601("2026-11-01T00:00:00Z")
    );
    assert!(parse_iso8601("1000000-12-31T23:59:59-23:59").is_some());
    let bad_ts = "1000001-01-01T00:00:00Z 2026-13-01T00:00:00Z 2026-01-01T00:00:61Z 2026-01-01T00:00:00+24:00 2026-01-01T00:00:00 é-11-01T00:00:00Z";
    for ts in bad_ts.split(' ') {
        assert_eq!(parse_iso8601(ts), None, "{ts}");
    }
}
