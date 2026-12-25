//! Agent costs for a session tree (`GET /v1/sessions/{id}/agent_costs`).

use serde_json::Value;

use super::SessionError;
use super::json::Obj;
use super::requests::{cursor_query, malformed, session_path};

const PAGE_SIZE: u32 = 1000;

fn format_cost_usd(cost_usd: f64) -> String {
    if !cost_usd.is_finite() || cost_usd <= 0.0 {
        return "$0.00".to_owned();
    }
    if cost_usd < 0.01 {
        return "<$0.01".to_owned();
    }
    format!("${cost_usd:.2}")
}

client_records! {
    [Clone, PartialEq] pub struct AgentCost { id: String, cost_usd: Option<f64>, estimated_cost_usd: Option<f64> }
}

enum AgentCostRead {
    Missing,
    First(SessionError),
    Failed(SessionError),
}

impl_fns! {
    AgentCost {
        #[must_use]
        pub fn label(&self) -> Option<String> =>
            self.cost_usd.map(format_cost_usd).or_else(|| self.estimated_cost_usd.map(|c| format!("~{}", format_cost_usd(c))));
    }
}

fns! {
    fn finite(value: Option<&Value>) -> Option<f64> => value.and_then(Value::as_f64).filter(|c| c.is_finite());
    fn page_from(value: &Value) -> Result<(Vec<AgentCost>, Option<String>), String> => {
        let obj = Obj::of(value, "agent costs")?;
        let costs = obj.req_list("data", |entry| {
            let row = Obj::of(entry, "agent cost")?;
            Ok(AgentCost { id: row.req_str("id")?, cost_usd: finite(row.get("cost_usd")), estimated_cost_usd: finite(row.get("estimated_cost_usd")) })
        })?;
        Ok((costs, obj.next_last_id()?))
    };
}

client_methods! {
    pub dispatched agent_costs(&self, session_id: &str) -> Option<Vec<AgentCost>> => {
        let path = session_path(session_id, "/agent_costs")?;
        let read = match self.agent_cost_pages(&path).await {
            Err(AgentCostRead::Failed(_)) => self.agent_cost_pages(&path).await,
            read => read,
        };
        match read {
            Ok(costs) => Ok(Some(costs)),
            Err(AgentCostRead::Missing) => Ok(None),
            Err(AgentCostRead::First(error) | AgentCostRead::Failed(error)) => Err(error),
        }
    };
    async fn agent_cost_pages(&self, path: &str) -> raw Result<Vec<AgentCost>, AgentCostRead> => {
        let (mut costs, mut after) = (Vec::new(), None::<String>);
        loop {
            let first = after.is_none();
            let value = match self.get_json(path, &cursor_query(PAGE_SIZE, after.as_deref())).await {
                Ok(value) => value,
                Err(SessionError::HttpStatus { status: 404 }) if first => return Err(AgentCostRead::Missing),
                Err(error) if first => return Err(AgentCostRead::First(error)),
                Err(error) => return Err(AgentCostRead::Failed(error)),
            };
            let (page, next) = page_from(&value).map_err(|d| AgentCostRead::First(malformed(path)(d)))?;
            costs.extend(page);
            match next {
                Some(next) if after.as_ref() != Some(&next) => after = Some(next),
                _ => return Ok(costs),
            }
        }
    };
}

#[cfg(test)]
#[path = "agent_costs_tests.rs"]
mod tests;
