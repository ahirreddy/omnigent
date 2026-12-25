//! The caller's spend (`GET /v1/usage`) and the Usage page's windows and breakdowns.

use std::collections::BTreeMap;

use serde_json::{Map, Value};

use super::json::Obj;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;
use crate::schedule::{MAX_DATE_YEAR, days_from_civil, number as number_in};

pub_structs! {
    #[derive(Debug, Clone, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct DailyCost => "Spend on one UTC day." {
        pub day: String, pub cost_usd: f64,
    }
    #[derive(Debug, Clone, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ModelCost => "Model cost in one session." {
        pub model: String, pub cost_usd: f64,
    }
    #[derive(Debug, Clone, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SessionUsage => "One session's spend, sub-agents included." {
        pub id: String, pub title: Option<String>, pub created_at: i64, pub updated_at: i64,
        pub cost_usd: f64, pub models: Vec<ModelCost>, pub harness: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct UsageReport => "Spend report." {
        pub daily_costs: Vec<DailyCost>, pub sessions: Vec<SessionUsage>,
    }
    #[derive(Debug, Clone, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct CostShare => "Harness or model cost breakdown row." {
        pub name: String, pub cost_usd: f64,
    }
    #[derive(Debug, Clone, PartialEq, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct UsageWindow => "Usage report filtered to a date window." {
        pub total_cost_usd: f64, pub daily_costs: Vec<DailyCost>, pub sessions: Vec<SessionUsage>,
        pub by_harness: Vec<CostShare>, pub by_model: Vec<CostShare>,
    }
}

/// The `YYYY-MM-DD` UTC day of Unix second `now`.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "usage_day"))]
pub fn utc_day(now: i64) -> String {
    // Howard Hinnant's `civil_from_days`.
    let days = now.div_euclid(86_400) + 719_468;
    let era = days.div_euclid(146_097);
    let day_of_era = days - era * 146_097;
    let year_of_era =
        (day_of_era - day_of_era / 1460 + day_of_era / 36_524 - day_of_era / 146_096) / 365;
    let day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    let month_index = (5 * day_of_year + 2) / 153;
    let day = day_of_year - (153 * month_index + 2) / 5 + 1;
    let month = if month_index < 10 {
        month_index + 3
    } else {
        month_index - 9
    };
    let year = year_of_era + era * 400 + i64::from(month <= 2);
    format!("{year:04}-{month:02}-{day:02}")
}

/// The first day of a window of `days` days ending today (UTC), as the web's presets start it.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "usage_window_start"))]
pub fn window_start(days: u32, now: i64) -> String {
    utc_day(now.saturating_sub(i64::from(days.saturating_sub(1)) * 86_400))
}

fn day_seconds(day: &str) -> Option<i64> {
    let mut parts = day.splitn(3, '-');
    let year = number_in(parts.next()?, &(0_i64..=MAX_DATE_YEAR))?;
    let month = number_in(parts.next()?, &(1_i64..=12))?;
    let day = number_in(parts.next()?, &(1_i64..=31))?;
    Some(days_from_civil(year, month, day) * 86_400)
}

fn shares(totals: BTreeMap<String, f64>) -> Vec<CostShare> {
    let mut shares: Vec<CostShare> = totals
        .into_iter()
        .map(|(name, cost_usd)| CostShare { name, cost_usd })
        .collect();
    shares.sort_by(|left, right| right.cost_usd.total_cmp(&left.cost_usd));
    shares
}

/// `report` within `since..=until` (inclusive `YYYY-MM-DD` UTC days; `None` is open-ended).
#[must_use]
pub fn usage_window(report: &UsageReport, since: Option<&str>, until: Option<&str>) -> UsageWindow {
    let daily_costs: Vec<DailyCost> = report
        .daily_costs
        .iter()
        .filter(|cost| since.is_none_or(|since| cost.day.as_str() >= since))
        .filter(|cost| until.is_none_or(|until| cost.day.as_str() <= until))
        .cloned()
        .collect();
    let from = since.and_then(day_seconds).unwrap_or(i64::MIN);
    let to = until
        .and_then(day_seconds)
        .map_or(i64::MAX, |start| start + 86_399);
    let sessions: Vec<SessionUsage> = report
        .sessions
        .iter()
        .filter(|session| (from..=to).contains(&session.updated_at))
        .cloned()
        .collect();
    let daily_total: f64 = daily_costs.iter().map(|cost| cost.cost_usd).sum();
    let total_cost_usd = if daily_total > 0.0 {
        daily_total
    } else {
        sessions.iter().map(|session| session.cost_usd).sum()
    };
    let mut by_harness = BTreeMap::new();
    let mut by_model = BTreeMap::new();
    for session in &sessions {
        let harness = session.harness.clone().unwrap_or_else(|| "Unknown".into());
        *by_harness.entry(harness).or_insert(0.0) += session.cost_usd;
        for entry in &session.models {
            *by_model.entry(entry.model.clone()).or_insert(0.0) += entry.cost_usd;
        }
    }
    UsageWindow {
        total_cost_usd,
        daily_costs,
        sessions,
        by_harness: shares(by_harness),
        by_model: shares(by_model),
    }
}

/// `$1.23`, or `<$0.01` for a positive amount under a cent.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn format_cost_usd(cost_usd: f64) -> String {
    if cost_usd > 0.0 && cost_usd < 0.01 {
        "<$0.01".to_owned()
    } else {
        format!("${cost_usd:.2}")
    }
}

fn seconds(object: &Map<String, Value>, key: &str) -> Result<i64, String> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(0),
        Some(value) => value
            .as_i64()
            .ok_or_else(|| format!("`{key}` is not an integer")),
    }
}

fn session_from(value: &Value) -> Result<SessionUsage, String> {
    let obj = Obj::of(value, "a session")?;
    let mut models = obj
        .obj("models")?
        .map(|map| {
            map.0
                .iter()
                .map(|(model, cost)| {
                    Ok(ModelCost {
                        model: model.clone(),
                        cost_usd: cost
                            .as_f64()
                            .ok_or_else(|| format!("model `{model}` cost is not a number"))?,
                    })
                })
                .collect::<Result<Vec<_>, String>>()
        })
        .transpose()?
        .unwrap_or_default();
    models.sort_by(|left, right| right.cost_usd.total_cmp(&left.cost_usd));
    decode_obj! { obj => SessionUsage {
        id: req_str, title: non_empty, created_at = seconds(obj.0, "created_at")?,
        updated_at = seconds(obj.0, "updated_at")?, cost_usd = obj.opt_f64("cost_usd")?.unwrap_or(0.0),
        = models, harness: str,
    }}
}

fn report_from(value: &Value) -> Result<UsageReport, String> {
    let obj = Obj::of(value, "the usage report")?;
    decode_obj! { obj => UsageReport {
        daily_costs: map_objs("daily_costs", |d| decode_obj! { d => DailyCost { day: req_str, cost_usd = d.opt_f64("cost_usd")?.unwrap_or(0.0) } }),
        sessions: list("sessions", session_from),
    }}
}

impl<T: HttpTransport> ClientCore<T> {
    /// The caller's spend (`GET /v1/usage`).
    pub async fn usage_report(&self) -> Result<UsageReport, SessionError> {
        self.get_decoded("/v1/usage", &[], report_from).await
    }
}

#[cfg(test)]
#[path = "usage_tests.rs"]
mod tests;
