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

fn rule_text(rule: &str, end: ScheduleEnd) -> ScheduleModel {
    ScheduleModel {
        preset: SchedulePreset::Custom,
        frequency: ScheduleFrequency::Rule,
        rule: rule.to_owned(),
        end,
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
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn presets_custom_and_minute_rules_build_and_round_trip() {
    for (preset, expected) in [
        (SchedulePreset::Hourly, "FREQ=HOURLY;BYMINUTE=30"),
        (SchedulePreset::Daily, "FREQ=DAILY;BYHOUR=8;BYMINUTE=30"),
        (
            SchedulePreset::Weekdays,
            "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=30",
        ),
    ] {
        let built = build_rrule(&model(preset));
        assert_eq!(built, expected);
        let parsed = parse_rrule(&built).unwrap();
        assert_eq!((parsed.preset, parsed.minute), (preset, 30));
    }
    let weekly = ScheduleModel {
        weekdays: vec![Weekday::Friday, Weekday::Monday, Weekday::Friday],
        ..model(SchedulePreset::Weekly)
    };
    assert_eq!(
        build_rrule(&weekly),
        "FREQ=WEEKLY;BYDAY=MO,FR;BYHOUR=8;BYMINUTE=30"
    );
    assert_eq!(
        build_rrule(&ScheduleModel {
            weekdays: Vec::new(),
            ..model(SchedulePreset::Weekly)
        }),
        "FREQ=WEEKLY;BYDAY=MO;BYHOUR=8;BYMINUTE=30"
    );

    let custom = |frequency| ScheduleModel {
        frequency,
        interval: 3,
        month_days: vec![15, 1],
        month: 3,
        ..model(SchedulePreset::Custom)
    };
    assert_eq!(
        build_rrule(&custom(ScheduleFrequency::Monthly)),
        "FREQ=MONTHLY;INTERVAL=3;BYMONTHDAY=1,15;BYHOUR=8;BYMINUTE=30"
    );
    assert_eq!(
        build_rrule(&custom(ScheduleFrequency::Yearly)),
        "FREQ=YEARLY;INTERVAL=3;BYMONTH=3;BYMONTHDAY=1,15;BYHOUR=8;BYMINUTE=30"
    );
    assert_eq!(
        parse_rrule("FREQ=MONTHLY;BYHOUR=8;BYMINUTE=5;BYMONTHDAY=3,1")
            .unwrap()
            .month_days,
        [1, 3]
    );
    assert_eq!(
        parse_rrule("RRULE:FREQ=WEEKLY;BYDAY=FR,MO;BYHOUR=8;BYMINUTE=0")
            .unwrap()
            .weekdays,
        [Weekday::Monday, Weekday::Friday]
    );

    for interval in [10, 60, MAX_MINUTE_INTERVAL] {
        let rule = build_rrule(&minutes(interval));
        let parsed = parse_rrule(&rule).unwrap();
        assert_eq!(
            (parsed.frequency, parsed.interval),
            (ScheduleFrequency::Minutely, interval)
        );
        for end in [ScheduleEnd::Count(3), ScheduleEnd::Until(1_830_297_599)] {
            let ended = ScheduleModel {
                end,
                ..parsed.clone()
            };
            assert_eq!(parse_rrule(&build_rrule(&ended)), Some(ended));
        }
    }
    assert_eq!(
        build_rrule(&minutes(u16::MAX)),
        format!("FREQ=MINUTELY;INTERVAL={MAX_MINUTE_INTERVAL}")
    );
    assert_eq!(
        (
            format_until(0).as_str(),
            parse_until("20000229T120000Z"),
            parse_until("2026110xT000000Z")
        ),
        ("19700101T000000Z", Some(951_825_600), None)
    );
}

#[test]
fn unrepresentable_rules_open_as_text_and_malformed_ones_are_rejected() {
    for bad in [
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;COUNT=1",
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;COUNT=3;UNTIL=20261231T235959Z",
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;UNTIL=20260230T000000Z",
        "FREQ=DAILY;BYHOUR=8=9;BYMINUTE=0",
        "FREQ=DAILY;BYHOUR=9;BYMINUTE=0;BYHOUR=10",
        "",
    ] {
        assert_eq!(parse_rrule(bad), None, "{bad}");
    }
    for rule in [
        "FREQ=DAILY;BYHOUR=8",
        "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=9,10,11;BYMINUTE=0",
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;BYMONTHDAY=3",
        "FREQ=MINUTELY;INTERVAL=10;BYMINUTE=5",
        "FREQ=MINUTELY;INTERVAL=5",
    ] {
        let parsed = parse_rrule(rule);
        assert_eq!(parsed, Some(rule_text(rule, ScheduleEnd::Never)), "{rule}");
        assert_eq!(parsed.map(|m| build_rrule(&m)).as_deref(), Some(rule));
    }
    let until = "FREQ=MONTHLY;BYDAY=1MO;BYHOUR=9;BYMINUTE=0;UNTIL=20271231T155959Z";
    assert_eq!(build_rrule(&parse_rrule(until).unwrap()), until);
    let stored = parse_rrule(" rrule:count=3;freq=daily;byhour=9;byminute=0 ").unwrap();
    assert_eq!(
        (stored.preset, stored.end),
        (SchedulePreset::Daily, ScheduleEnd::Count(3))
    );
}

#[test]
fn validates_rule_text_schedules_and_minute_interval_limits() {
    assert_eq!(validate_rule_text(" rrule:freq=daily;byhour=9,17 "), None);
    for (rule, words) in [
        ("  ", "Enter a recurrence rule"),
        ("FREQ=DAILY\nBYHOUR=9", "one RRULE line"),
        ("FREQ=DAILY;COUNT=3", "under Ends"),
        ("FREQ=DAILY;DTSTART=20260101", "DTSTART"),
        ("FREQ=FORTNIGHTLY", "Include a FREQ"),
    ] {
        assert!(
            validate_rule_text(rule).unwrap_or_default().contains(words),
            "{rule}"
        );
    }
    assert_eq!(normalize_rule_text(" Rrule:freq=daily "), "FREQ=DAILY");
    assert_eq!(
        recurring_rule(&ScheduleModel {
            end: ScheduleEnd::Count(4),
            ..model(SchedulePreset::Weekdays)
        }),
        "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=30"
    );

    let now = 1_793_865_600;
    let mut daily = model(SchedulePreset::Daily);
    assert_eq!(
        validate_schedule(&daily, now, false, ScheduleLimits::SAVED),
        None
    );
    daily.end = ScheduleEnd::Count(1);
    assert!(validate_schedule(&daily, now, false, ScheduleLimits::SAVED).is_some());
    daily.end = ScheduleEnd::Until(now - 1);
    assert!(validate_schedule(&daily, now, false, ScheduleLimits::SAVED).is_some());
    assert_eq!(
        validate_schedule(&daily, now, true, ScheduleLimits::SAVED),
        None
    );
    assert!(!needs_anchored_scheduling(&daily) && needs_anchored_scheduling(&minutes(10)));

    let limits = |subhour, continues: bool, host: bool| ScheduleLimits {
        subhour_supported: subhour,
        opens_new_sandbox: !continues && !host,
        new_sandbox_subhour_supported: false,
    };
    let min = ScheduleFrequency::Minutely;
    assert_eq!(
        minimum_schedule_interval(min, limits(true, false, true)),
        10
    );
    assert_eq!(
        minimum_schedule_interval(min, limits(true, false, false)),
        60
    );
    assert_eq!(
        minimum_schedule_interval(min, limits(false, true, true)),
        60
    );
    assert_eq!(
        validate_schedule(
            &minutes(10),
            0,
            false,
            ScheduleLimits {
                new_sandbox_subhour_supported: true,
                ..limits(true, false, false)
            }
        ),
        None
    );
    assert!(validate_schedule(&minutes(9), 0, false, limits(true, true, true)).is_some());
    assert!(validate_schedule(&minutes(30), 0, false, limits(true, false, false)).is_some());
    assert!(validate_schedule(&minutes(10), 0, false, limits(false, true, true)).is_some());
    assert_eq!(
        validate_schedule(&minutes(60), 0, false, limits(false, false, false)),
        None
    );
}

#[test]
fn describes_schedules_and_keeps_untranslatable_rules_verbatim() {
    for (rule, text) in [
        (
            "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=0",
            "Weekdays at 8:00 AM",
        ),
        (
            "FREQ=WEEKLY;BYDAY=SA,SU;BYHOUR=0;BYMINUTE=0",
            "Weekends at 12:00 AM",
        ),
        (
            "FREQ=WEEKLY;BYDAY=MO,FR;BYHOUR=14;BYMINUTE=30",
            "Weekly on Monday and Friday at 2:30 PM",
        ),
        ("FREQ=HOURLY;INTERVAL=2;BYMINUTE=15", "Every 2 hours at :15"),
        (
            "FREQ=MONTHLY;BYMONTHDAY=1,2,23;BYHOUR=12;BYMINUTE=5",
            "Monthly on the 1st, 2nd, and 23rd at 12:05 PM",
        ),
        (
            "FREQ=YEARLY;INTERVAL=2;BYMONTH=3;BYMONTHDAY=1;BYHOUR=9;BYMINUTE=0",
            "Every 2 years in March on the 1st at 9:00 AM",
        ),
        (
            "RRULE:FREQ=MINUTELY;INTERVAL=10;COUNT=3",
            "Every 10 minutes",
        ),
        (
            "FREQ=MONTHLY;BYDAY=1MO;BYHOUR=9;BYMINUTE=0",
            "FREQ=MONTHLY;BYDAY=1MO;BYHOUR=9;BYMINUTE=0",
        ),
        (
            "FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=SU,MO;BYHOUR=9;BYMINUTE=0",
            "FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=SU,MO;BYHOUR=9;BYMINUTE=0",
        ),
        (
            "FREQ=MINUTELY;INTERVAL=10;BYDAY=MO",
            "FREQ=MINUTELY;INTERVAL=10;BYDAY=MO",
        ),
    ] {
        assert_eq!(describe_schedule(rule), text, "{rule}");
    }
    let reminder = "FREQ=YEARLY;BYMONTH=11;BYMONTHDAY=12;BYHOUR=23;BYMINUTE=0;COUNT=1";
    assert_eq!(
        describe_schedule_in(reminder, Some("UTC")),
        "Once on November 12 at 11:00 PM UTC"
    );
    assert_eq!(
        describe_schedule_in(&format!("RRULE:{reminder}"), Some("Asia/Tokyo")),
        "Once on November 12 at 11:00 PM (Asia/Tokyo)"
    );
    assert_eq!(
        describe_schedule_in("FREQ=DAILY;BYHOUR=9;BYMINUTE=0;COUNT=1", Some("UTC")),
        "Once: Every day at 9:00 AM"
    );
    assert_eq!(
        describe_schedule("FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=4;BYHOUR=9,17;BYMINUTE=0;COUNT=1"),
        "Once: FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=4;BYHOUR=9,17;BYMINUTE=0"
    );
}

#[test]
fn formats_next_run_and_parses_iso8601_timestamps() {
    let now = 1_000_000;
    assert_eq!(format_next_run(now - 5, now), "soon");
    assert_eq!(format_next_run(now + 60, now), "in 1 min");
    assert_eq!(format_next_run(now + 59 * 60 + 40, now), "in 1 hour");
    assert_eq!(format_next_run(now + 3 * 86_400, now), "in 3 days");
    let max_days = i64::MAX / 86_400;
    assert_eq!(format_next_run(i64::MIN, i64::MAX), "soon");
    assert_eq!(format_next_run(i64::MAX, -1), format!("in {max_days} days"));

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
    for bad in [
        "1000001-01-01T00:00:00Z",
        "2026-13-01T00:00:00Z",
        "2026-01-01T00:00:61Z",
        "2026-01-01T00:00:00+24:00",
        "2026-01-01T00:00:00",
        "é-11-01T00:00:00Z",
    ] {
        assert_eq!(parse_iso8601(bad), None, "{bad}");
    }
}
