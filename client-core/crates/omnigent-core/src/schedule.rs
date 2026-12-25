//! Automation schedules and their text.

use crate::macros::{
    build, choose, enum_table, lut, methods, pub_consts, pub_enums, pub_structs, str_table, table,
};
use std::collections::{BTreeMap, BTreeSet};
use std::ops::RangeInclusive;

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum Weekday { Monday, Tuesday, Wednesday, Thursday, Friday, Saturday, Sunday }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SchedulePreset { Hourly, Daily, Weekdays, Weekly, Custom }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ScheduleFrequency { Minutely, Hourly, Daily, Weekly, Monthly, Yearly, Rule }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ScheduleEnd {
        #[default] Never, Count(#[cfg_attr(feature = "uniffi", uniffi(name = "count"))] u32), Until(#[cfg_attr(feature = "uniffi", uniffi(name = "at"))] i64)
    }
}

enum_table! {
    impl Weekday;
    /// Every day, Monday first.
    pub const ALL: [Self; 7];
    const fn code;
    /// English day name.
    #[must_use] pub const fn name;
    fn from_code;
    {
        Monday => ("MO", "Monday"), Tuesday => ("TU", "Tuesday"), Wednesday => ("WE", "Wednesday"),
        Thursday => ("TH", "Thursday"), Friday => ("FR", "Friday"), Saturday => ("SA", "Saturday"),
        Sunday => ("SU", "Sunday"),
    }
}

impl ScheduleFrequency {
    fn from_code(code: &str) -> Option<Self> {
        str_table!(code;
            "MINUTELY" => Self::Minutely, "HOURLY" => Self::Hourly, "DAILY" => Self::Daily,
            "WEEKLY" => Self::Weekly, "MONTHLY" => Self::Monthly, "YEARLY" => Self::Yearly,
        )
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ScheduleModel {
        pub preset: SchedulePreset, pub hour: u8, pub minute: u8, pub weekdays: Vec<Weekday>, pub frequency: ScheduleFrequency,
        pub interval: u16, pub month_days: Vec<u16>, pub month: u8, pub rule: String, pub end: ScheduleEnd,
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)] pub struct ScheduleLimits { pub subhour_supported: bool, pub opens_new_sandbox: bool, pub new_sandbox_subhour_supported: bool }
}

impl Default for ScheduleModel {
    fn default() -> Self {
        build! { Self { preset: SchedulePreset::Daily, hour: 9, minute: 0, weekdays: vec![Weekday::Monday], frequency: ScheduleFrequency::Daily, interval: 1, month_days: vec![1], month: 1, rule: String::new(), end: ScheduleEnd::Never } }
    }
}
pub_consts! {
    const WEEKDAYS: [Weekday; 5] = table! { Weekday::Monday, Weekday::Tuesday, Weekday::Wednesday, Weekday::Thursday, Weekday::Friday };
    const MIN_COUNT: u32 = 2;
    const MAX_COUNT: u32 = 2_147_483_647;
    pub const MAX_MINUTE_INTERVAL: u16 = 366 * 60 => "The longest minute interval: 366 days.";
    pub const MIN_SUBHOUR_MINUTE_INTERVAL: u16 = 10 => "The shortest minute interval where the server runs schedules under an hour.";
    pub const MIN_HOURLY_MINUTE_INTERVAL: u16 = 60 => "The shortest minute interval elsewhere: an hour.";
    const RULE_PREFIX: &str = "RRULE:";
    const RULE_FREQUENCIES: [&str; 7] = table! { "SECONDLY", "MINUTELY", "HOURLY", "DAILY", "WEEKLY", "MONTHLY", "YEARLY" };
    const RULE_FIELDS: &str = "FREQ INTERVAL WKST BYSECOND BYMINUTE BYHOUR BYDAY BYMONTHDAY BYYEARDAY BYWEEKNO BYMONTH BYSETPOS BYEASTER";
    const MONTH_NAMES: [&str; 12] = table! { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };
    pub(crate) const MAX_DATE_YEAR: i64 = 1_000_000;
}
impl ScheduleLimits {
    /// Limits that allow every interval a server could run, for reading saved rules.
    pub const SAVED: Self = Self {
        subhour_supported: true,
        opens_new_sandbox: false,
        new_sandbox_subhour_supported: true,
    };
}
fn sorted_unique<T: Ord>(mut items: Vec<T>) -> Vec<T> {
    items.sort_unstable();
    items.dedup();
    items
}
fn join_or<S: std::borrow::Borrow<str>>(items: &[S], fallback: &str) -> String {
    choose! { items.is_empty() => fallback.to_owned(); items.join(",") }
}
pub(crate) fn number<T: std::str::FromStr + PartialOrd>(
    value: &str,
    range: &RangeInclusive<T>,
) -> Option<T> {
    value.parse::<T>().ok().filter(|n| range.contains(n))
}
fn rule_values<'a>(parts: &'a BTreeMap<String, String>, key: &str) -> Vec<&'a str> {
    parts
        .get(key)
        .map_or_else(Vec::new, |v| v.split(',').collect())
}
methods! {
    fn sorted_days(days: &[Weekday]) -> Vec<Weekday> { sorted_unique(days.to_vec()) }
    fn sorted_month_days(days: &[u16]) -> Vec<u16> { sorted_unique(days.iter().copied().filter(|d| (1..=31).contains(d)).collect()) }
    fn join_codes(days: &[Weekday]) -> String { let codes: Vec<&str> = sorted_days(days).into_iter().map(Weekday::code).collect(); join_or(&codes, "MO") }
    fn join_month_days(days: &[u16]) -> String { let nums: Vec<String> = sorted_month_days(days).iter().map(u16::to_string).collect(); join_or(&nums, "1") }
    #[must_use] pub const fn minimum_schedule_interval(frequency: ScheduleFrequency, limits: ScheduleLimits) -> u16 => "The smallest interval `frequency` allows under `limits`." {
        if !matches!(frequency, ScheduleFrequency::Minutely) { return 1; }
        choose! { limits.subhour_supported && (!limits.opens_new_sandbox || limits.new_sandbox_subhour_supported) => MIN_SUBHOUR_MINUTE_INTERVAL; MIN_HOURLY_MINUTE_INTERVAL }
    }
    #[must_use] pub fn format_until(seconds: i64) -> String => "`UNTIL`'s form of Unix second `seconds`: `20261231T235959Z`." {
        let (day, time) = (crate::client::usage::utc_day(seconds).replace('-', ""), seconds.rem_euclid(86_400));
        format!("{day}T{:02}{:02}{:02}Z", time / 3600, time % 3600 / 60, time % 60)
    }
    #[must_use] pub fn parse_until(value: &str) -> Option<i64> => "Unix seconds of an `UNTIL` value, or `None`." {
        let (date, time) = value.strip_suffix('Z')?.split_once('T')?;
        let digits = |p: &str, len: usize| p.len() == len && p.bytes().all(|b| b.is_ascii_digit());
        if !digits(date, 8) || !digits(time, 6) { return None; }
        let ((year, md), (hour, ms)) = (date.split_at_checked(4)?, time.split_at_checked(2)?);
        let ((month, day), (minute, second)) = (md.split_at_checked(2)?, ms.split_at_checked(2)?);
        parse_iso8601(&format!("{year}-{month}-{day}T{hour}:{minute}:{second}Z")).filter(|&s| format_until(s) == value)
    }
    #[must_use] pub fn validate_schedule(model: &ScheduleModel, now: i64, allow_past_end: bool, limits: ScheduleLimits) -> Option<String> => "Why the editor cannot save `model`, or `None`." {
        let is_custom = model.preset == SchedulePreset::Custom;
        if is_custom && model.frequency == ScheduleFrequency::Rule { return validate_rule_text(&model.rule).or_else(|| end_problem(model, now, allow_past_end)); }
        if is_custom && let Some(p) = interval_problem(model.frequency, model.interval, limits) { return Some(p); }
        if (model.preset == SchedulePreset::Weekly || (is_custom && model.frequency == ScheduleFrequency::Weekly)) && model.weekdays.is_empty() { return Some("Pick at least one day of the week.".to_owned()); }
        if is_custom && matches!(model.frequency, ScheduleFrequency::Monthly | ScheduleFrequency::Yearly) && sorted_month_days(&model.month_days).is_empty() { return Some("Pick at least one day of the month.".to_owned()); }
        end_problem(model, now, allow_past_end)
    }
    fn end_problem(model: &ScheduleModel, now: i64, allow_past_end: bool) -> Option<String> {
        lut! { model.end;
            ScheduleEnd::Count(c) if !(MIN_COUNT..=MAX_COUNT).contains(&c) => Some("Enter at least 2 occurrences (at most 2,147,483,647).".to_owned());
            ScheduleEnd::Until(u) if !allow_past_end && u <= now => Some("Choose an end date in the future.".to_owned());
            ScheduleEnd::Never | ScheduleEnd::Count(_) | ScheduleEnd::Until(_) => None;
        }
    }
    #[must_use] pub fn validate_rule_text(rule: &str) -> Option<String> => "What is wrong with the shape of RRULE editor text, or `None`." {
        let text = normalize_rule_text(rule);
        if text.is_empty() { return Some("Enter a recurrence rule, such as FREQ=DAILY;BYHOUR=9;BYMINUTE=0.".to_owned()); }
        if text.contains(['\r', '\n']) { return Some("Enter one RRULE line. Choose the timezone below instead of DTSTART;TZID.".to_owned()); }
        let Some(parts) = rule_segments(&text, false) else { return Some("Write the rule as NAME=VALUE pairs separated by semicolons, using each name once.".to_owned()); };
        if parts.iter().any(|(k, _)| k == "COUNT" || k == "UNTIL") { return Some("Set when the schedule ends under Ends instead of with COUNT or UNTIL.".to_owned()); }
        if let Some((unknown, _)) = parts.iter().find(|(k, _)| !RULE_FIELDS.split(' ').any(|f| f == k)) { return Some(format!("{unknown} isn't a supported rule field.")); }
        if !parts.iter().find(|(k, _)| k == "FREQ").is_some_and(|(_, v)| RULE_FREQUENCIES.contains(&v.as_str())) { return Some("Include a FREQ such as MINUTELY, HOURLY, DAILY, WEEKLY, MONTHLY or YEARLY.".to_owned()); }
        None
    }
    fn interval_problem(frequency: ScheduleFrequency, interval: u16, limits: ScheduleLimits) -> Option<String> {
        let (minimum, maximum) = (minimum_schedule_interval(frequency, limits), maximum_schedule_interval(frequency));
        if (minimum..=maximum).contains(&interval) { return None; }
        if frequency == ScheduleFrequency::Minutely && interval < MIN_HOURLY_MINUTE_INTERVAL {
            if !limits.subhour_supported { return Some("This server requires schedules of at least 60 minutes.".to_owned()); }
            if minimum == MIN_HOURLY_MINUTE_INTERVAL { return Some("New sandbox sessions require schedules of at least 60 minutes. Continue in the same session or use a connected host for shorter intervals.".to_owned()); }
        }
        Some(format!("Interval must be a whole number of at least {minimum} and at most {maximum}."))
    }
    fn build_recurrence(model: &ScheduleModel) -> String {
        let (hour, minute) = (model.hour.min(23), model.minute.min(59));
        let time = format!("BYHOUR={hour};BYMINUTE={minute}");
        lut! { model.preset;
            SchedulePreset::Hourly => format!("FREQ=HOURLY;BYMINUTE={minute}");
            SchedulePreset::Daily => format!("FREQ=DAILY;{time}");
            SchedulePreset::Weekdays => format!("FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;{time}");
            SchedulePreset::Weekly => format!("FREQ=WEEKLY;BYDAY={};{time}", join_codes(&model.weekdays));
            SchedulePreset::Custom => {
                let iv = model.interval.clamp(1, maximum_schedule_interval(model.frequency));
                lut! { model.frequency;
                    ScheduleFrequency::Minutely => format!("FREQ=MINUTELY;INTERVAL={iv}");
                    ScheduleFrequency::Hourly => format!("FREQ=HOURLY;INTERVAL={iv};BYMINUTE={minute}");
                    ScheduleFrequency::Daily => format!("FREQ=DAILY;INTERVAL={iv};{time}");
                    ScheduleFrequency::Weekly => format!("FREQ=WEEKLY;INTERVAL={iv};BYDAY={};{time}", join_codes(&model.weekdays));
                    ScheduleFrequency::Monthly => format!("FREQ=MONTHLY;INTERVAL={iv};BYMONTHDAY={};{time}", join_month_days(&model.month_days));
                    ScheduleFrequency::Yearly => format!("FREQ=YEARLY;INTERVAL={iv};BYMONTH={};BYMONTHDAY={};{time}", model.month.clamp(1, 12), join_month_days(&model.month_days));
                    ScheduleFrequency::Rule => normalize_rule_text(&model.rule);
                }
            };
        }
    }
    fn rule_parts(rrule: &str) -> Option<BTreeMap<String, String>> {
        let body = rrule.trim();
        let parts: BTreeMap<String, String> = rule_segments(body.strip_prefix(RULE_PREFIX).unwrap_or(body), true)?.into_iter().collect();
        parts.contains_key("FREQ").then_some(parts)
    }
    fn rule_segments(body: &str, skip_empty: bool) -> Option<Vec<(String, String)>> {
        let (mut parts, mut seen) = (Vec::new(), BTreeSet::new());
        for seg in body.split(';') {
            if skip_empty && seg.is_empty() { continue; }
            let (k, v) = seg.split_once('=')?;
            if k.is_empty() || v.is_empty() || v.contains('=') { return None; }
            let k = k.to_ascii_uppercase();
            if !seen.insert(k.clone()) { return None; }
            parts.push((k, v.to_ascii_uppercase()));
        }
        Some(parts)
    }
    fn weekdays_part(value: &str) -> Option<Vec<Weekday>> { Some(sorted_days(&value.split(',').map(Weekday::from_code).collect::<Option<Vec<_>>>()?)) }
    fn month_days_part(value: &str) -> Option<Vec<u16>> { Some(sorted_month_days(&value.split(',').map(|d| number(d, &(1_u16..=31))).collect::<Option<Vec<_>>>()?)) }
    fn parse_visual_rule(parts: &BTreeMap<String, String>) -> Option<ScheduleModel> {
        let frequency = ScheduleFrequency::from_code(parts.get("FREQ")?)?;
        let mut allowed = vec!["FREQ", "INTERVAL"];
        if frequency != ScheduleFrequency::Minutely { allowed.push("BYMINUTE"); }
        lut! { frequency;
            ScheduleFrequency::Minutely | ScheduleFrequency::Hourly => {};
            ScheduleFrequency::Daily => allowed.push("BYHOUR");
            ScheduleFrequency::Weekly => allowed.extend(["BYHOUR", "BYDAY"]);
            ScheduleFrequency::Monthly => allowed.extend(["BYHOUR", "BYMONTHDAY"]);
            ScheduleFrequency::Yearly => allowed.extend(["BYHOUR", "BYMONTHDAY", "BYMONTH"]);
            ScheduleFrequency::Rule => return None;
        }
        if parts.keys().any(|k| !allowed.contains(&k.as_str())) { return None; }
        let defaults = ScheduleModel::default();
        let interval = number(parts.get("INTERVAL").map_or("1", String::as_str), &(1_u16..=maximum_schedule_interval(frequency)))?;
        if interval < minimum_schedule_interval(frequency, ScheduleLimits::SAVED) { return None; }
        let minute = choose! { frequency == ScheduleFrequency::Minutely => defaults.minute; number(parts.get("BYMINUTE")?, &(0_u8..=59))? };
        let hour = choose! { matches!(frequency, ScheduleFrequency::Minutely | ScheduleFrequency::Hourly) => defaults.hour; number(parts.get("BYHOUR")?, &(0_u8..=23))? };
        let mut model = build! { ScheduleModel { preset: SchedulePreset::Custom, hour, minute, frequency, interval, ..defaults } };
        if frequency == ScheduleFrequency::Weekly { model.weekdays = weekdays_part(parts.get("BYDAY")?)?; }
        if matches!(frequency, ScheduleFrequency::Monthly | ScheduleFrequency::Yearly) { model.month_days = month_days_part(parts.get("BYMONTHDAY")?)?; }
        if frequency == ScheduleFrequency::Yearly { model.month = number(parts.get("BYMONTH")?, &(1_u8..=12))?; }
        if interval == 1 {
            model.preset = lut! { frequency;
                ScheduleFrequency::Hourly => SchedulePreset::Hourly; ScheduleFrequency::Daily => SchedulePreset::Daily;
                ScheduleFrequency::Weekly if model.weekdays == WEEKDAYS => SchedulePreset::Weekdays;
                ScheduleFrequency::Weekly => SchedulePreset::Weekly; _ => SchedulePreset::Custom;
            };
        }
        Some(model)
    }
    #[must_use] pub fn clock_time(hour: u8, minute: u8) -> String => "`8:00 AM`, `12:30 PM`." {
        format!("{}:{minute:02} {}", choose! { hour.is_multiple_of(12) => 12; hour % 12 }, choose! { hour < 12 => "AM"; "PM" })
    }
    fn join_list(items: &[String]) -> String {
        lut! { items; [] => String::new(); [only] => only.clone(); [a, b] => format!("{a} and {b}"); [head @ .., last] => format!("{}, and {last}", head.join(", ")); }
    }
    fn ordinal(day: u16) -> String {
        format!("{day}{}", lut! { (day % 10, day % 100); (_, 11..=13) => "th"; (1, _) => "st"; (2, _) => "nd"; (3, _) => "rd"; _ => "th"; })
    }
    fn day_names(days: &[Weekday]) -> String { join_list(&days.iter().map(|d| d.name().to_owned()).collect::<Vec<_>>()) }
    #[must_use] pub fn describe_schedule_in(rrule: &str, timezone: Option<&str>) -> String => "[`describe_schedule`] for a rule kept in `timezone`, which a one-time rule names." {
        describe_once(rrule, timezone).or_else(|| describe(rrule)).unwrap_or_else(|| rrule.to_owned())
    }
    fn describe_once(rrule: &str, timezone: Option<&str>) -> Option<String> {
        let parts = rule_parts(rrule)?;
        if parts.get("COUNT").map(String::as_str) != Some("1") { return None; }
        let single = |k: &str| parts.get(k).is_none_or(|v| !v.contains(','));
        let month = parts.get("BYMONTH").filter(|v| !v.contains(',')).and_then(|v| number(v, &(1_usize..=12))).and_then(|m| MONTH_NAMES.get(m - 1));
        let day = parts.get("BYMONTHDAY").filter(|v| !v.contains(',')).and_then(|v| number(v, &(1_u8..=31)));
        if let (Some("YEARLY"), Some(month), Some(day), true, true) = (parts.get("FREQ").map(String::as_str), month, day, single("BYHOUR"), single("BYMINUTE")) {
            let (hour, minute) = (first_number(parts.get("BYHOUR"), 23_u8)?, first_number(parts.get("BYMINUTE"), 59_u8)?);
            let zone = lut! { timezone.filter(|z| !z.is_empty()); None => String::new(); Some("UTC") => " UTC".to_owned(); Some(z) => format!(" ({z})"); };
            return Some(format!("Once on {month} {day} at {}{zone}", clock_time(hour, minute)));
        }
        let body = rrule.trim();
        let recurring: Vec<&str> = body.strip_prefix("RRULE:").unwrap_or(body).split(';')
            .filter(|p| !p.split_once('=').is_some_and(|(k, _)| k.trim().eq_ignore_ascii_case("COUNT"))).collect();
        Some(format!("Once: {}", describe_schedule(&recurring.join(";"))))
    }
    fn first_number(value: Option<&String>, high: u8) -> Option<u8> { lut! { value; None => Some(0); Some(v) => number(v.split(',').next()?, &(0..=high)); } }
    fn describe(rrule: &str) -> Option<String> {
        let parts = rule_parts(rrule)?;
        if !phrases_state_every_field(&parts) { return None; }
        let frequency = ScheduleFrequency::from_code(parts.get("FREQ")?)?;
        if frequency == ScheduleFrequency::Minutely { return describe_minutely(&parts); }
        let (hour, minute) = (first_number(parts.get("BYHOUR"), 23_u8)?, first_number(parts.get("BYMINUTE"), 59_u8)?);
        let at = format!(" at {}", clock_time(hour, minute));
        let interval = lut! { parts.get("INTERVAL"); None => 1; Some(v) => number(v, &(1_u16..=u16::MAX))?; };
        let days = lut! { parts.get("BYDAY"); None => Vec::new(); Some(v) => weekdays_part(v)?; };
        let on_days = lut! { parts.get("BYMONTHDAY"); None => String::new(); Some(v) => format!(" on the {}", join_list(&month_days_part(v)?.into_iter().map(ordinal).collect::<Vec<_>>())); };
        Some(lut! { frequency;
            ScheduleFrequency::Minutely | ScheduleFrequency::Rule => return None;
            ScheduleFrequency::Hourly => describe_hourly(interval, minute);
            ScheduleFrequency::Daily if interval > 1 => format!("Every {interval} days{at}");
            ScheduleFrequency::Daily => format!("Every day{at}");
            ScheduleFrequency::Weekly => describe_weekly(interval, &days) + &at;
            ScheduleFrequency::Monthly if interval > 1 => format!("Every {interval} months{on_days}{at}");
            ScheduleFrequency::Monthly => format!("Monthly{on_days}{at}");
            ScheduleFrequency::Yearly => {
                let months = lut! { parts.get("BYMONTH"); None => String::new(); Some(v) => format!(" in {}", month_names(v)?); };
                choose! { interval > 1 => format!("Every {interval} years{months}{on_days}{at}"); format!("Yearly{months}{on_days}{at}") }
            };
        })
    }
    fn phrases_state_every_field(parts: &BTreeMap<String, String>) -> bool {
        if ["BYSETPOS", "BYYEARDAY", "BYWEEKNO", "BYEASTER"].iter().any(|k| parts.contains_key(*k)) { return false; }
        let list = |k: &str| rule_values(parts, k);
        let within = |vs: &[&str], r: RangeInclusive<i64>| vs.iter().all(|v| number(v, &r).is_some());
        if !within(&list("BYSECOND"), 0..=0) { return false; }
        let (hours, minutes, months, month_days, weekdays) = (list("BYHOUR"), list("BYMINUTE"), list("BYMONTH"), list("BYMONTHDAY"), list("BYDAY"));
        if hours.len() > 1 || minutes.len() > 1 || weekdays.iter().any(|d| Weekday::from_code(d).is_none()) || !within(&hours, 0..=23) || !within(&minutes, 0..=59) || !within(&months, 1..=12) || !within(&month_days, 1..=31) { return false; }
        let interval = parts.get("INTERVAL").and_then(|v| number(v, &(1_i64..=i64::MAX))).unwrap_or(1);
        let day_filters = weekdays.len() + months.len() + month_days.len();
        lut! { parts.get("FREQ").map(String::as_str);
            Some("MINUTELY") => true;
            Some("SECONDLY") => day_filters + hours.len() + minutes.len() == 0;
            Some("HOURLY") => hours.is_empty() && day_filters == 0;
            Some("DAILY") => day_filters == 0;
            Some("WEEKLY") => months.len() + month_days.len() == 0 && !(interval > 1 && parts.get("WKST").is_some_and(|s| s != "MO"));
            Some("MONTHLY") => weekdays.len() + months.len() == 0;
            Some("YEARLY") => weekdays.is_empty() && (month_days.is_empty() || !months.is_empty());
            _ => false;
        }
    }
    fn describe_minutely(parts: &BTreeMap<String, String>) -> Option<String> {
        if parts.keys().any(|k| k.starts_with("BY")) { return None; }
        let interval = lut! { parts.get("INTERVAL"); None => 1; Some(v) => number(v, &(1_u32..=u32::MAX))?; };
        Some(choose! { interval == 1 => "Every minute".to_owned(); format!("Every {interval} minutes") })
    }
    fn describe_hourly(interval: u16, minute: u8) -> String {
        if interval > 1 { format!("Every {interval} hours at :{minute:02}") } else if minute == 0 { "Hourly".to_owned() } else { format!("Hourly at :{minute:02}") }
    }
    fn describe_weekly(interval: u16, days: &[Weekday]) -> String {
        if interval > 1 { return choose! { days.is_empty() => format!("Every {interval} weeks"); format!("Every {interval} weeks on {}", day_names(days)) }; }
        lut! { days; [] => "Weekly".to_owned(); d if d == WEEKDAYS => "Weekdays".to_owned(); d if d == Weekday::ALL => "Every day".to_owned(); [Weekday::Saturday, Weekday::Sunday] => "Weekends".to_owned(); _ => format!("Weekly on {}", day_names(days)); }
    }
    fn month_names(value: &str) -> Option<String> {
        Some(value.split(',').map(|m| number(m, &(1_usize..=12)).and_then(|m| MONTH_NAMES.get(m - 1)).copied()).collect::<Option<Vec<_>>>()?.join(", "))
    }
    fn plural(count: i64, noun: &str) -> String { choose! { count == 1 => format!("{count} {noun}"); format!("{count} {noun}s") } }
    pub(crate) const fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
        let year = choose! { month <= 2 => year - 1; year };
        let era = choose! { year >= 0 => year; year - 399 } / 400;
        let (yoe, mi) = (year - era * 400, choose! { month > 2 => month - 3; month + 9 });
        let doy = (153 * mi + 2) / 5 + day - 1;
        era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }
    #[must_use] pub fn parse_iso8601(value: &str) -> Option<i64> => "Unix seconds of an ISO 8601 date-time with a zone, or `None`." {
        let (date, rest) = value.trim().split_once(['T', ' '])?;
        let mut date = date.splitn(3, '-');
        let (year, month, day) = (number(date.next()?, &(0_i64..=MAX_DATE_YEAR))?, number(date.next()?, &(1_i64..=12))?, number(date.next()?, &(1_i64..=31))?);
        let (time, offset) = if let Some(time) = rest.strip_suffix(['Z', 'z']) { (time, 0) } else {
            let (time, zone) = rest.split_at(rest.rfind(['+', '-'])?);
            let sign = choose! { zone.starts_with('-') => -1; 1 };
            let (zh, zm) = zone.get(1..)?.split_once(':').unwrap_or((zone.get(1..)?, "0"));
            (time, sign * (number(zh, &(0_i64..=23))? * 3600 + number(zm, &(0_i64..=59))? * 60))
        };
        let mut time = time.splitn(3, ':');
        let (hour, minute) = (number(time.next()?, &(0_i64..=23))?, number(time.next()?, &(0_i64..=59))?);
        let second = lut! { time.next(); None => 0; Some(s) => number(s.split('.').next()?, &(0_i64..=60))?; };
        Some(days_from_civil(year, month, day) * 86_400 + hour * 3600 + minute * 60 + second - offset)
    }
}
/// The rule body (no `RRULE:` prefix) for `model`, as the web builds it.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "build_schedule_rrule"))]
pub fn build_rrule(model: &ScheduleModel) -> String {
    let rule = build_recurrence(model);
    lut! { model.end; ScheduleEnd::Never => rule; ScheduleEnd::Count(c) => format!("{rule};COUNT={}", c.max(MIN_COUNT)); ScheduleEnd::Until(u) => format!("{rule};UNTIL={}", format_until(u)); }
}
/// The largest interval `frequency` allows.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub const fn maximum_schedule_interval(frequency: ScheduleFrequency) -> u16 {
    choose! { matches!(frequency, ScheduleFrequency::Minutely) => MAX_MINUTE_INTERVAL; 366 }
}
/// RRULE editor text as the server reads it: no `RRULE:` prefix, upper case.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "normalize_schedule_rule"))]
pub fn normalize_rule_text(rule: &str) -> String {
    let text = rule.trim();
    text.get(..RULE_PREFIX.len())
        .filter(|p| p.eq_ignore_ascii_case(RULE_PREFIX))
        .and_then(|_| text.get(RULE_PREFIX.len()..))
        .unwrap_or(text)
        .to_uppercase()
}
/// The rule without its `COUNT` or `UNTIL`, as the RRULE editor starts from it.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "recurring_schedule_rrule"))]
pub fn recurring_rule(model: &ScheduleModel) -> String {
    build_recurrence(model)
}
/// Whether `model` needs a server with anchored scheduling (`automations_v2`).
#[must_use]
#[cfg_attr(
    feature = "uniffi",
    uniffi::export(name = "schedule_needs_anchored_scheduling")
)]
pub fn needs_anchored_scheduling(model: &ScheduleModel) -> bool {
    model.preset == SchedulePreset::Custom || matches!(model.end, ScheduleEnd::Count(_))
}
/// The editor model for a stored rule, as the web reads one.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "parse_schedule_rrule"))]
pub fn parse_rrule(rrule: &str) -> Option<ScheduleModel> {
    let parts = rule_segments(&normalize_rule_text(rrule), true)?;
    if parts.is_empty() {
        return None;
    }
    let lookup: BTreeMap<String, String> = parts.iter().cloned().collect();
    let end = lut! { (lookup.get("COUNT"), lookup.get("UNTIL"));
        (None, None) => ScheduleEnd::Never;
        (Some(c), None) => ScheduleEnd::Count(number(c, &(MIN_COUNT..=MAX_COUNT))?);
        (None, Some(u)) => ScheduleEnd::Until(parse_until(u)?);
        (Some(_), Some(_)) => return None;
    };
    let recurring: Vec<(String, String)> = parts
        .into_iter()
        .filter(|(k, _)| k != "COUNT" && k != "UNTIL")
        .collect();
    let model = parse_visual_rule(&recurring.iter().cloned().collect()).unwrap_or_else(|| {
        let raw = recurring
            .iter()
            .map(|(k, v)| format!("{k}={v}"))
            .collect::<Vec<_>>()
            .join(";");
        build! { ScheduleModel { preset: SchedulePreset::Custom, frequency: ScheduleFrequency::Rule, rule: raw, ..ScheduleModel::default() } }
    });
    Some(ScheduleModel { end, ..model })
}
/// A readable summary of `rrule`.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn describe_schedule(rrule: &str) -> String {
    describe_schedule_in(rrule, None)
}
/// How far the server's next fire is from `now`, both Unix seconds.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn format_next_run(next_run_at: i64, now: i64) -> String {
    const MINUTE: i64 = 60;
    const HOUR: i64 = 60 * MINUTE;
    const DAY: i64 = 24 * HOUR;
    let delta = next_run_at.saturating_sub(now);
    if delta < MINUTE {
        return "soon".to_owned();
    }
    let rounded = |unit: i64| delta.saturating_add(unit / 2) / unit;
    let minutes = rounded(MINUTE);
    if minutes < 60 {
        return format!("in {}", plural(minutes, "min"));
    }
    let hours = rounded(HOUR);
    if hours < 24 {
        return format!("in {}", plural(hours, "hour"));
    }
    format!("in {}", plural(rounded(DAY), "day"))
}

#[cfg(test)]
#[path = "schedule_tests.rs"]
mod tests;
