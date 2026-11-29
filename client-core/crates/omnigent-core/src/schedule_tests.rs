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

#[test]
fn presets_build_the_web_rules() {
    assert_eq!(
        build_rrule(&model(SchedulePreset::Hourly)),
        "FREQ=HOURLY;BYMINUTE=30"
    );
    assert_eq!(
        build_rrule(&model(SchedulePreset::Daily)),
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=30"
    );
    assert_eq!(
        build_rrule(&model(SchedulePreset::Weekdays)),
        "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=30"
    );
    let weekly = ScheduleModel {
        weekdays: vec![Weekday::Friday, Weekday::Monday, Weekday::Friday],
        ..model(SchedulePreset::Weekly)
    };
    assert_eq!(
        build_rrule(&weekly),
        "FREQ=WEEKLY;BYDAY=MO,FR;BYHOUR=8;BYMINUTE=30"
    );
    let no_days = ScheduleModel {
        weekdays: Vec::new(),
        ..model(SchedulePreset::Weekly)
    };
    assert_eq!(
        build_rrule(&no_days),
        "FREQ=WEEKLY;BYDAY=MO;BYHOUR=8;BYMINUTE=30"
    );
}

#[test]
fn custom_rules_carry_interval_and_days() {
    let custom = |frequency| ScheduleModel {
        frequency,
        interval: 3,
        month_days: vec![15, 1],
        month: 3,
        ..model(SchedulePreset::Custom)
    };
    assert_eq!(
        build_rrule(&custom(ScheduleFrequency::Hourly)),
        "FREQ=HOURLY;INTERVAL=3;BYMINUTE=30"
    );
    assert_eq!(
        build_rrule(&custom(ScheduleFrequency::Monthly)),
        "FREQ=MONTHLY;INTERVAL=3;BYMONTHDAY=1,15;BYHOUR=8;BYMINUTE=30"
    );
    assert_eq!(
        build_rrule(&custom(ScheduleFrequency::Yearly)),
        "FREQ=YEARLY;INTERVAL=3;BYMONTH=3;BYMONTHDAY=1,15;BYHOUR=8;BYMINUTE=30"
    );
}

#[test]
fn parsing_round_trips_and_names_the_preset() {
    for preset in [
        SchedulePreset::Hourly,
        SchedulePreset::Daily,
        SchedulePreset::Weekdays,
    ] {
        let parsed = parse_rrule(&build_rrule(&model(preset))).unwrap();
        assert_eq!(parsed.preset, preset);
        assert_eq!(parsed.minute, 30);
    }
    let weekly = parse_rrule("RRULE:FREQ=WEEKLY;BYDAY=FR,MO;BYHOUR=8;BYMINUTE=0").unwrap();
    assert_eq!(weekly.preset, SchedulePreset::Weekly);
    assert_eq!(weekly.weekdays, vec![Weekday::Monday, Weekday::Friday]);
    let every_two = parse_rrule("FREQ=DAILY;INTERVAL=2;BYHOUR=6;BYMINUTE=5").unwrap();
    assert_eq!(every_two.preset, SchedulePreset::Custom);
    assert_eq!(every_two.interval, 2);
    assert_eq!(
        build_rrule(&every_two),
        "FREQ=DAILY;INTERVAL=2;BYHOUR=6;BYMINUTE=5"
    );
}

#[test]
fn rules_whose_ending_the_editor_cannot_show_are_left_alone() {
    for rule in [
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;COUNT=1",
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;COUNT=3;UNTIL=20261231T235959Z",
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;UNTIL=20260230T000000Z",
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;UNTIL=2026-12-31",
        "FREQ=DAILY;BYHOUR=9;BYMINUTE=0;BYHOUR=10",
        "garbage",
        "",
    ] {
        assert_eq!(parse_rrule(rule), None, "{rule}");
    }
}

/// The model a rule the visual controls can't show opens as: its text, its ending apart.
fn rule_text(rule: &str, end: ScheduleEnd) -> ScheduleModel {
    ScheduleModel {
        preset: SchedulePreset::Custom,
        frequency: ScheduleFrequency::Rule,
        rule: rule.to_owned(),
        end,
        ..ScheduleModel::default()
    }
}

#[test]
fn rules_the_visual_controls_cannot_show_open_as_rrule_text() {
    // `scheduleBuilder.test.ts`: written as stored, with COUNT or UNTIL moved to the ending.
    for rule in [
        "FREQ=DAILY;BYHOUR=8",
        "FREQ=SECONDLY;BYMINUTE=0",
        "FREQ=WEEKLY;BYDAY=XX;BYHOUR=8;BYMINUTE=0",
        "FREQ=DAILY;BYHOUR=25;BYMINUTE=0",
        "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=9,10,11,12,13,14,15,16,17;BYMINUTE=0",
    ] {
        let parsed = parse_rrule(rule);
        assert_eq!(parsed, Some(rule_text(rule, ScheduleEnd::Never)), "{rule}");
        assert_eq!(
            parsed.map(|model| build_rrule(&model)).as_deref(),
            Some(rule)
        );
    }
    assert_eq!(
        parse_rrule("FREQ=YEARLY;BYWEEKNO=1;BYDAY=MO;BYHOUR=9;BYMINUTE=0;COUNT=3"),
        Some(rule_text(
            "FREQ=YEARLY;BYWEEKNO=1;BYDAY=MO;BYHOUR=9;BYMINUTE=0",
            ScheduleEnd::Count(3)
        ))
    );
    let until = "FREQ=MONTHLY;BYDAY=1MO;BYHOUR=9;BYMINUTE=0;UNTIL=20271231T155959Z";
    let parsed = parse_rrule(until).unwrap();
    assert_eq!(parsed.rule, "FREQ=MONTHLY;BYDAY=1MO;BYHOUR=9;BYMINUTE=0");
    assert_eq!(build_rrule(&parsed), until);
    // Stored in any case, with a lower-case prefix and spaces, as the server accepts.
    let stored = parse_rrule(" rrule:count=3;freq=daily;byhour=9;byminute=0 ").unwrap();
    assert_eq!(stored.preset, SchedulePreset::Daily);
    assert_eq!(stored.end, ScheduleEnd::Count(3));
    assert_eq!(
        build_rrule(&rule_text(
            " rrule:freq=yearly;byeaster=0 ",
            ScheduleEnd::Never
        )),
        "FREQ=YEARLY;BYEASTER=0"
    );
}

#[test]
fn rrule_text_is_checked_for_its_shape_only() {
    let problem = |rule: &str| validate_rule_text(rule);
    assert_eq!(problem("FREQ=YEARLY;BYEASTER=0"), None);
    assert_eq!(problem(" rrule:freq=daily;byhour=9,17 "), None);
    for (rule, words) in [
        ("  ", "Enter a recurrence rule"),
        ("FREQ=DAILY\nBYHOUR=9", "one RRULE line"),
        ("FREQ=DAILY;", "NAME=VALUE pairs"),
        ("FREQ=DAILY;FREQ=WEEKLY", "NAME=VALUE pairs"),
        ("FREQ=DAILY;COUNT=3", "under Ends"),
        (
            "FREQ=DAILY;DTSTART=20260101",
            "DTSTART isn't a supported rule field.",
        ),
        ("BYHOUR=9", "Include a FREQ"),
        ("FREQ=FORTNIGHTLY", "Include a FREQ"),
    ] {
        let text = problem(rule).unwrap_or_default();
        assert!(text.contains(words), "{rule:?}: {text}");
    }
    let mut ruled = rule_text("FREQ=DAILY;BYHOUR=9,17", ScheduleEnd::Until(10));
    assert_eq!(
        validate_schedule(&ruled, 100, false, ScheduleLimits::SAVED).as_deref(),
        Some("Choose an end date in the future.")
    );
    assert_eq!(
        validate_schedule(&ruled, 100, true, ScheduleLimits::SAVED),
        None
    );
    ruled.rule = "FREQ=DAILY;UNTIL=20261231T235959Z".to_owned();
    assert!(validate_schedule(&ruled, 0, true, ScheduleLimits::SAVED).is_some());
    assert_eq!(
        recurring_rule(&ScheduleModel {
            end: ScheduleEnd::Count(4),
            ..model(SchedulePreset::Weekdays)
        }),
        "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=30"
    );
    assert_eq!(normalize_rule_text(" Rrule:freq=daily "), "FREQ=DAILY");
}

#[test]
fn summaries_show_a_rule_their_phrases_cannot_state_as_written() {
    // `scheduleText.test.ts`: a summary never describes a different schedule.
    for rule in [
        "FREQ=HOURLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=9,10,11,12,13,14,15,16,17;BYMINUTE=0",
        "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=9,10,11,12,13,14,15,16,17;BYMINUTE=0",
        "FREQ=DAILY;BYHOUR=9;BYMINUTE=0,30",
        "FREQ=DAILY;BYDAY=MO;BYHOUR=9;BYMINUTE=0",
        "FREQ=MONTHLY;BYDAY=1MO;BYHOUR=9;BYMINUTE=0",
        "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1;BYHOUR=9;BYMINUTE=0",
        "FREQ=MONTHLY;BYMONTHDAY=-1;BYHOUR=9;BYMINUTE=0",
        "FREQ=MONTHLY;BYMONTH=1,4,7,10;BYMONTHDAY=1;BYHOUR=9;BYMINUTE=0",
        "FREQ=YEARLY;BYMONTHDAY=1;BYHOUR=9;BYMINUTE=0",
        "FREQ=YEARLY;BYMONTH=1,13;BYMONTHDAY=1;BYHOUR=9;BYMINUTE=0",
        "FREQ=YEARLY;BYWEEKNO=1;BYDAY=MO;BYHOUR=9;BYMINUTE=0",
        "FREQ=YEARLY;BYEASTER=0;BYHOUR=9;BYMINUTE=0",
        "FREQ=DAILY;BYHOUR=9;BYMINUTE=0;BYSECOND=30",
        "FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=SU,MO;BYHOUR=9;BYMINUTE=0",
    ] {
        assert_eq!(describe_schedule(rule), rule);
    }
    assert_eq!(
        describe_schedule("FREQ=WEEKLY;INTERVAL=2;WKST=MO;BYDAY=MO;BYHOUR=9;BYMINUTE=0"),
        "Every 2 weeks on Monday at 9:00 AM"
    );
}

#[test]
fn describes_like_the_web() {
    let cases = [
        (
            "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=0",
            "Weekdays at 8:00 AM",
        ),
        ("FREQ=DAILY;BYHOUR=9;BYMINUTE=0", "Every day at 9:00 AM"),
        (
            "FREQ=WEEKLY;BYDAY=MO,FR;BYHOUR=14;BYMINUTE=30",
            "Weekly on Monday and Friday at 2:30 PM",
        ),
        (
            "FREQ=WEEKLY;BYDAY=SA,SU;BYHOUR=0;BYMINUTE=0",
            "Weekends at 12:00 AM",
        ),
        ("FREQ=HOURLY;INTERVAL=2;BYMINUTE=15", "Every 2 hours at :15"),
        ("FREQ=HOURLY;BYMINUTE=0", "Hourly"),
        ("FREQ=HOURLY;BYMINUTE=30", "Hourly at :30"),
        (
            "FREQ=MONTHLY;INTERVAL=3;BYMONTHDAY=1,15;BYHOUR=6;BYMINUTE=0",
            "Every 3 months on the 1st and 15th at 6:00 AM",
        ),
        (
            "FREQ=YEARLY;INTERVAL=2;BYMONTH=3;BYMONTHDAY=1;BYHOUR=9;BYMINUTE=0",
            "Every 2 years in March on the 1st at 9:00 AM",
        ),
        (
            "FREQ=MONTHLY;BYMONTHDAY=1,2,23;BYHOUR=12;BYMINUTE=5",
            "Monthly on the 1st, 2nd, and 23rd at 12:05 PM",
        ),
        ("not a rule", "not a rule"),
    ];
    for (rule, text) in cases {
        assert_eq!(describe_schedule(rule), text, "{rule}");
    }
}

#[test]
fn next_run_rounds_and_promotes() {
    let now = 1_000_000;
    assert_eq!(format_next_run(now - 5, now), "soon");
    assert_eq!(format_next_run(now + 30, now), "soon");
    assert_eq!(format_next_run(now + 60, now), "in 1 min");
    assert_eq!(format_next_run(now + 8 * 60, now), "in 8 mins");
    assert_eq!(format_next_run(now + 59 * 60 + 40, now), "in 1 hour");
    assert_eq!(format_next_run(now + 109 * 60, now), "in 2 hours");
    assert_eq!(format_next_run(now + 23 * 3600 + 40 * 60, now), "in 1 day");
    assert_eq!(format_next_run(now + 3 * 86_400, now), "in 3 days");
}

#[test]
fn iso_timestamps_with_zones() {
    assert_eq!(parse_iso8601("1970-01-01T00:00:00+00:00"), Some(0));
    assert_eq!(parse_iso8601("2026-11-05T08:00:00Z"), Some(1_793_865_600));
    assert_eq!(
        parse_iso8601("2026-11-05T03:00:00.250-05:00"),
        Some(1_793_865_600)
    );
    assert_eq!(
        parse_iso8601("2000-02-29T12:00:00+05:30"),
        Some(951_805_800)
    );
    assert_eq!(parse_iso8601("2026-11-05T08:00:00"), None);
    assert_eq!(parse_iso8601("tomorrow"), None);
}

#[test]
fn end_conditions_round_trip() {
    let count = parse_rrule("FREQ=DAILY;BYHOUR=8;BYMINUTE=0;COUNT=3").unwrap();
    assert_eq!(count.end, ScheduleEnd::Count(3));
    assert_eq!(
        build_rrule(&count),
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;COUNT=3"
    );
    let until = parse_rrule("FREQ=HOURLY;BYMINUTE=15;UNTIL=20261231T235959Z").unwrap();
    assert_eq!(until.end, ScheduleEnd::Until(1_798_761_599));
    assert_eq!(
        build_rrule(&until),
        "FREQ=HOURLY;BYMINUTE=15;UNTIL=20261231T235959Z"
    );
    assert_eq!(format_until(0), "19700101T000000Z");
    assert_eq!(parse_until("20000229T120000Z"), Some(951_825_600));
}

#[test]
fn validation_matches_the_web() {
    let now = 1_793_865_600;
    let mut daily = model(SchedulePreset::Daily);
    assert_eq!(
        validate_schedule(&daily, now, false, ScheduleLimits::SAVED),
        None
    );
    daily.end = ScheduleEnd::Count(1);
    assert!(
        validate_schedule(&daily, now, false, ScheduleLimits::SAVED)
            .unwrap()
            .contains("at least 2")
    );
    daily.end = ScheduleEnd::Until(now - 1);
    assert_eq!(
        validate_schedule(&daily, now, false, ScheduleLimits::SAVED).as_deref(),
        Some("Choose an end date in the future.")
    );
    assert_eq!(
        validate_schedule(&daily, now, true, ScheduleLimits::SAVED),
        None
    );
    let weekly = ScheduleModel {
        weekdays: Vec::new(),
        ..model(SchedulePreset::Weekly)
    };
    assert!(validate_schedule(&weekly, now, false, ScheduleLimits::SAVED).is_some());
    assert!(!needs_anchored_scheduling(&daily));
    daily.end = ScheduleEnd::Count(4);
    assert!(needs_anchored_scheduling(&daily));
    assert!(needs_anchored_scheduling(&model(SchedulePreset::Custom)));
}

#[test]
fn next_run_text_survives_the_ends_of_the_64_bit_range() {
    assert_eq!(format_next_run(i64::MIN, i64::MAX), "soon");
    assert_eq!(format_next_run(i64::MAX, i64::MAX), "soon");
    let days = i64::MAX / 86_400;
    assert_eq!(format_next_run(i64::MAX, 0), format!("in {days} days"));
    // The difference itself overflows, and clamps the same way.
    assert_eq!(format_next_run(i64::MAX, -1), format!("in {days} days"));
}

#[test]
fn a_date_with_an_enormous_year_is_rejected_rather_than_overflowing() {
    for bad in [
        "9223372036854775807-01-01T00:00:00Z",
        "1000001-01-01T00:00:00Z",
        "-1-01-01T00:00:00Z",
        "2026-13-01T00:00:00Z",
        "2026-01-32T00:00:00Z",
        "2026-01-01T24:00:00Z",
        "2026-01-01T00:60:00Z",
        "2026-01-01T00:00:61Z",
        "2026-01-01T00:00:00+24:00",
        "2026-01-01T00:00:00+00:60",
        "2026-01-01T00:00:00",
        "2026-01-01",
        "",
    ] {
        assert_eq!(parse_iso8601(bad), None, "{bad}");
    }
    assert!(parse_iso8601("1000000-12-31T23:59:59-23:59").is_some());
}

#[test]
fn a_next_run_at_the_integer_limits_still_formats() {
    assert_eq!(format_next_run(i64::MIN, i64::MAX), "soon");
    assert!(format_next_run(i64::MAX, i64::MIN).ends_with("days"));
    assert!(format_next_run(i64::MAX, 0).ends_with("days"));
}

#[test]
fn every_weekday_has_its_name() {
    let names: Vec<&str> = Weekday::ALL.iter().map(|day| day.name()).collect();
    assert_eq!(
        names,
        [
            "Monday",
            "Tuesday",
            "Wednesday",
            "Thursday",
            "Friday",
            "Saturday",
            "Sunday"
        ]
    );
}

#[test]
fn custom_rules_build_for_every_unit_and_fall_back_to_the_first_of_the_month() {
    let custom = |frequency, interval| ScheduleModel {
        preset: SchedulePreset::Custom,
        frequency,
        interval,
        hour: 8,
        minute: 0,
        ..ScheduleModel::default()
    };
    let weekly = ScheduleModel {
        weekdays: vec![Weekday::Friday, Weekday::Monday],
        ..custom(ScheduleFrequency::Weekly, 2)
    };
    assert_eq!(
        build_rrule(&weekly),
        "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,FR;BYHOUR=8;BYMINUTE=0"
    );
    let monthly = ScheduleModel {
        month_days: vec![40, 0],
        ..custom(ScheduleFrequency::Monthly, 1)
    };
    assert!(
        build_rrule(&monthly).contains("BYMONTHDAY=1;"),
        "{}",
        build_rrule(&monthly)
    );
    assert_eq!(
        validate_schedule(&monthly, 0, false, ScheduleLimits::SAVED).as_deref(),
        Some("Pick at least one day of the month.")
    );
}

#[test]
fn a_rule_with_a_malformed_part_is_left_alone() {
    for rule in [
        "FREQ=DAILY;BYHOUR=8=9;BYMINUTE=0",
        "FREQ=DAILY;BYHOUR=8;BYHOUR=9;BYMINUTE=0",
    ] {
        assert_eq!(parse_rrule(rule), None, "{rule}");
    }
}

#[test]
fn a_rule_with_a_part_of_another_unit_opens_as_rrule_text() {
    for rule in [
        "FREQ=DAILY;BYHOUR=8;BYMINUTE=0;BYMONTHDAY=3",
        "FREQ=DAILY;INTERVAL=0;BYHOUR=8;BYMINUTE=0",
        "FREQ=DAILY;INTERVAL=367;BYHOUR=8;BYMINUTE=0",
        "FREQ=MONTHLY;BYHOUR=8;BYMINUTE=0",
        "FREQ=MONTHLY;BYHOUR=8;BYMINUTE=0;BYMONTHDAY=32",
        "FREQ=YEARLY;BYHOUR=8;BYMINUTE=0;BYMONTHDAY=3",
        "FREQ=YEARLY;BYHOUR=8;BYMINUTE=0;BYMONTHDAY=3;BYMONTH=13",
    ] {
        assert_eq!(
            parse_rrule(rule),
            Some(rule_text(rule, ScheduleEnd::Never)),
            "{rule}"
        );
    }
}

#[test]
fn monthly_and_yearly_rules_parse_as_custom() {
    let monthly = parse_rrule("FREQ=MONTHLY;BYHOUR=8;BYMINUTE=5;BYMONTHDAY=3,1").unwrap();
    assert_eq!(monthly.preset, SchedulePreset::Custom);
    assert_eq!(monthly.month_days, [1, 3]);
    let yearly = parse_rrule("FREQ=YEARLY;BYHOUR=8;BYMINUTE=5;BYMONTHDAY=3;BYMONTH=12").unwrap();
    assert_eq!(yearly.preset, SchedulePreset::Custom);
    assert_eq!(yearly.month, 12);
}

#[test]
fn an_until_needs_digits_in_both_halves() {
    assert_eq!(parse_until("2026110xT000000Z"), None);
    assert_eq!(parse_until("20261101T00000Z"), None);
    assert_eq!(
        parse_until(&format_until(1_793_800_000)),
        Some(1_793_800_000)
    );
}

#[test]
fn descriptions_cover_every_week_and_year_shape() {
    for (rule, text) in [
        (
            "FREQ=WEEKLY;INTERVAL=2;BYHOUR=9;BYMINUTE=0",
            "Every 2 weeks at 9:00 AM",
        ),
        (
            "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO;BYHOUR=9;BYMINUTE=0",
            "Every 2 weeks on Monday at 9:00 AM",
        ),
        ("FREQ=WEEKLY;BYHOUR=9;BYMINUTE=0", "Weekly at 9:00 AM"),
        (
            "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR,SA,SU;BYHOUR=9;BYMINUTE=0",
            "Every day at 9:00 AM",
        ),
        ("FREQ=YEARLY;BYHOUR=9;BYMINUTE=0", "Yearly at 9:00 AM"),
    ] {
        assert_eq!(describe_schedule(rule), text, "{rule}");
    }
}

#[test]
fn a_timestamp_without_seconds_reads_as_the_top_of_the_minute() {
    assert_eq!(
        parse_iso8601("2026-11-01T00:00Z"),
        parse_iso8601("2026-11-01T00:00:00Z")
    );
    assert_eq!(parse_iso8601("2026-11-01T00:00:61Z"), None);
    assert_eq!(parse_iso8601("2026-11-01"), None);
    assert_eq!(parse_iso8601("é-11-01T00:00:00Z"), None);
}

fn minutes(interval: u16) -> ScheduleModel {
    ScheduleModel {
        frequency: ScheduleFrequency::Minutely,
        interval,
        ..model(SchedulePreset::Custom)
    }
}

#[test]
fn minute_rules_read_as_intervals() {
    // `scheduleText.test.ts`: unrestricted minute intervals.
    assert_eq!(
        describe_schedule("FREQ=MINUTELY;INTERVAL=1"),
        "Every minute"
    );
    assert_eq!(describe_schedule("FREQ=MINUTELY"), "Every minute");
    assert_eq!(
        describe_schedule("FREQ=MINUTELY;INTERVAL=10"),
        "Every 10 minutes"
    );
    assert_eq!(
        describe_schedule("RRULE:FREQ=MINUTELY;INTERVAL=10;COUNT=3"),
        "Every 10 minutes"
    );
    // Filters the summary would drop keep the rule as it is.
    for rule in [
        "FREQ=MINUTELY;INTERVAL=10;BYDAY=MO",
        "FREQ=MINUTELY;INTERVAL=10;BYMONTH=3",
        "FREQ=MINUTELY;INTERVAL=60;BYDAY=MO",
        "FREQ=MINUTELY;INTERVAL=60;BYMONTH=3",
        "FREQ=MINUTELY;INTERVAL=10;BYSECOND=30",
    ] {
        assert_eq!(describe_schedule(rule), rule);
    }
}

#[test]
fn minute_rules_round_trip_through_the_editor() {
    assert_eq!(build_rrule(&minutes(10)), "FREQ=MINUTELY;INTERVAL=10");
    // The time fields don't apply to a minute rule.
    for interval in [10, 11, 60, MAX_MINUTE_INTERVAL] {
        let rule = build_rrule(&minutes(interval));
        let parsed = parse_rrule(&rule).unwrap();
        assert_eq!(parsed.preset, SchedulePreset::Custom, "{rule}");
        assert_eq!(parsed.frequency, ScheduleFrequency::Minutely);
        assert_eq!(parsed.interval, interval);
        assert_eq!(build_rrule(&parsed), rule);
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
}

#[test]
fn minute_rules_the_visual_controls_cannot_show_open_as_rrule_text() {
    // `scheduleBuilder.test.ts`: no silently discarded fields, and nothing a server refuses.
    for rule in [
        "FREQ=MINUTELY;INTERVAL=10;BYMINUTE=5",
        "FREQ=MINUTELY;INTERVAL=10;BYHOUR=9",
        "FREQ=MINUTELY;INTERVAL=10;BYSECOND=30",
        "FREQ=MINUTELY;INTERVAL=5",
        "FREQ=MINUTELY",
        "FREQ=MINUTELY;INTERVAL=21961",
    ] {
        assert_eq!(
            parse_rrule(rule),
            Some(rule_text(rule, ScheduleEnd::Never)),
            "{rule}"
        );
    }
}

#[test]
fn minute_intervals_follow_where_runs_go() {
    let limits =
        |subhour_supported, continues_session: bool, on_connected_host: bool| ScheduleLimits {
            subhour_supported,
            opens_new_sandbox: !continues_session && !on_connected_host,
            new_sandbox_subhour_supported: false,
        };
    let minute = ScheduleFrequency::Minutely;
    assert_eq!(
        minimum_schedule_interval(minute, limits(true, false, true)),
        10
    );
    assert_eq!(
        minimum_schedule_interval(minute, limits(true, true, false)),
        10
    );
    assert_eq!(
        minimum_schedule_interval(minute, limits(true, false, false)),
        60
    );
    assert_eq!(
        minimum_schedule_interval(minute, limits(false, true, true)),
        60
    );
    assert_eq!(
        minimum_schedule_interval(ScheduleFrequency::Hourly, limits(false, false, false)),
        1
    );

    let check = |interval, limits| validate_schedule(&minutes(interval), 0, false, limits);
    let sandbox = ScheduleLimits {
        new_sandbox_subhour_supported: true,
        ..limits(true, false, false)
    };
    assert_eq!(check(10, sandbox), None);
    assert_eq!(
        check(9, sandbox).as_deref(),
        Some("Interval must be a whole number of at least 10 and at most 21960.")
    );
    assert!(
        check(
            10,
            ScheduleLimits {
                subhour_supported: false,
                ..sandbox
            }
        )
        .is_some()
    );
    assert_eq!(check(10, limits(true, false, true)), None);
    assert_eq!(
        check(10, limits(false, true, true)).as_deref(),
        Some("This server requires schedules of at least 60 minutes.")
    );
    assert_eq!(
        check(30, limits(true, false, false)).as_deref(),
        Some(
            "New sandbox sessions require schedules of at least 60 minutes. Continue in the same session or use a connected host for shorter intervals."
        )
    );
    assert_eq!(
        check(9, limits(true, true, true)).as_deref(),
        Some("Interval must be a whole number of at least 10 and at most 21960.")
    );
    assert_eq!(check(60, limits(false, false, false)), None);
    let daily = ScheduleModel {
        frequency: ScheduleFrequency::Daily,
        interval: 367,
        ..model(SchedulePreset::Custom)
    };
    assert_eq!(
        validate_schedule(&daily, 0, false, ScheduleLimits::SAVED).as_deref(),
        Some("Interval must be a whole number of at least 1 and at most 366.")
    );
    assert!(needs_anchored_scheduling(&minutes(10)));
}

#[test]
fn one_time_rules_read_as_once_as_the_web_names_them() {
    // `scheduleText.test.ts`: a reminder's literal date, its zone, and other one-time shapes.
    let reminder = "FREQ=YEARLY;BYMONTH=11;BYMONTHDAY=12;BYHOUR=23;BYMINUTE=0;COUNT=1";
    assert_eq!(
        describe_schedule(reminder),
        "Once on November 12 at 11:00 PM"
    );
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
    // Several times, or a negative day, name no single moment.
    assert_eq!(
        describe_schedule("FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=-1;BYHOUR=9;BYMINUTE=0;COUNT=1"),
        "Once: FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=-1;BYHOUR=9;BYMINUTE=0"
    );
    assert_eq!(
        describe_schedule("FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=4;BYHOUR=9,17;BYMINUTE=0;COUNT=1"),
        "Once: FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=4;BYHOUR=9,17;BYMINUTE=0"
    );
    // More than one run is not one-time.
    assert_eq!(
        describe_schedule_in("FREQ=DAILY;BYHOUR=9;BYMINUTE=0;COUNT=2", Some("UTC")),
        "Every day at 9:00 AM"
    );
}
