//! The caller's spend (`GET /v1/usage`) and the Usage page's windows and breakdowns.
use super::json::Obj;
use crate::schedule::{MAX_DATE_YEAR, days_from_civil, number as number_in};
use serde_json::{Map, Value};
use std::collections::BTreeMap;
client_records! {
    [Clone, PartialEq] uniffi pub struct DailyCost { day: String, cost_usd: f64 }
    [Clone, PartialEq] uniffi pub struct ModelCost { model: String, cost_usd: f64 }
    [Clone, PartialEq] uniffi pub struct SessionUsage {
        id: String, title: Option<String>, created_at: i64, updated_at: i64,
        cost_usd: f64, models: Vec<ModelCost>, harness: Option<String>,
    }
    [Clone, PartialEq, Default] uniffi pub struct UsageReport { daily_costs: Vec<DailyCost>, sessions: Vec<SessionUsage> }
    [Clone, PartialEq] uniffi pub struct CostShare { name: String, cost_usd: f64 }
    [Clone, PartialEq, Default] uniffi pub struct UsageWindow {
        total_cost_usd: f64, daily_costs: Vec<DailyCost>, sessions: Vec<SessionUsage>,
        by_harness: Vec<CostShare>, by_model: Vec<CostShare>,
    }
}
#[must_use]
pub fn utc_day(now: i64) -> String {
    let days = now.div_euclid(86_400) + 719_468;
    let era = days.div_euclid(146_097);
    let doe = days - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let (day, month) = (
        doy - (153 * mp + 2) / 5 + 1,
        if mp < 10 { mp + 3 } else { mp - 9 },
    );
    format!(
        "{:04}-{month:02}-{day:02}",
        yoe + era * 400 + i64::from(month <= 2)
    )
}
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
    shares.sort_by(|l, r| r.cost_usd.total_cmp(&l.cost_usd));
    shares
}
#[must_use]
pub fn usage_window(report: &UsageReport, since: Option<&str>, until: Option<&str>) -> UsageWindow {
    let daily_costs: Vec<DailyCost> = report
        .daily_costs
        .iter()
        .filter(|c| {
            since.is_none_or(|s| c.day.as_str() >= s) && until.is_none_or(|u| c.day.as_str() <= u)
        })
        .cloned()
        .collect();
    let from = since.and_then(day_seconds).unwrap_or(i64::MIN);
    let to = until
        .and_then(day_seconds)
        .map_or(i64::MAX, |start| start + 86_399);
    let sessions: Vec<SessionUsage> = report
        .sessions
        .iter()
        .filter(|s| (from..=to).contains(&s.updated_at))
        .cloned()
        .collect();
    let daily_total: f64 = daily_costs.iter().map(|c| c.cost_usd).sum();
    let total_cost_usd = if daily_total > 0.0 {
        daily_total
    } else {
        sessions.iter().map(|s| s.cost_usd).sum()
    };
    let (mut by_harness, mut by_model) = (BTreeMap::new(), BTreeMap::new());
    for session in &sessions {
        *by_harness
            .entry(session.harness.clone().unwrap_or_else(|| "Unknown".into()))
            .or_insert(0.0) += session.cost_usd;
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
    models.sort_by(|l, r| r.cost_usd.total_cmp(&l.cost_usd));
    decode_obj! { obj => SessionUsage {
        id: req_str, title: non_empty, created_at = seconds(obj.0, "created_at")?,
        updated_at = seconds(obj.0, "updated_at")?, cost_usd = obj.opt_f64("cost_usd")?.unwrap_or(0.0),
        = models, harness: str,
    }}
}
decoders! {
    fn report_from(obj, "the usage report") -> UsageReport {
        daily_costs: map_objs("daily_costs", |d| decode_obj! { d => DailyCost { day: req_str, cost_usd = d.opt_f64("cost_usd")?.unwrap_or(0.0) } }),
        sessions: list("sessions", session_from),
    }
}
client_methods! {
    pub get usage_report(&self) -> UsageReport => ("/v1/usage", &[], report_from);
}
#[cfg(test)]
#[path = "usage_tests.rs"]
mod tests;
