//! What each agent of a session's tree cost, as the web's `useAgentCosts` reads it (`GET /v1/sessions/{id}/agent_costs`) and its `AgentCostTag` shows it.

use serde_json::Value;

use super::json::Obj;
use super::requests::{cursor_query, malformed, session_path};
use super::usage::format_cost_usd;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

const PAGE_SIZE: u32 = 1000;

pub_structs! {
    #[derive(Debug, Clone, PartialEq)] pub struct AgentCost => "One agent's cost." {
        pub id: String, pub cost_usd: Option<f64>, pub estimated_cost_usd: Option<f64>,
    }
}

impl AgentCost {
    /// Its tag: `$0.42`, `<$0.01`, or `~$0.10` for an estimate; `None` when unknown.
    #[must_use]
    pub fn label(&self) -> Option<String> {
        self.cost_usd.map(format_cost_usd).or_else(|| {
            self.estimated_cost_usd
                .map(|c| format!("~{}", format_cost_usd(c)))
        })
    }
}

fn finite(value: Option<&Value>) -> Option<f64> {
    value
        .and_then(Value::as_f64)
        .filter(|cost| cost.is_finite())
}

fn page_from(value: &Value) -> Result<(Vec<AgentCost>, Option<String>), String> {
    let obj = Obj::of(value, "agent costs")?;
    let costs = obj.req_list("data", |entry| {
        let row = Obj::of(entry, "agent cost")?;
        Ok(AgentCost {
            id: row.req_str("id")?,
            cost_usd: finite(row.get("cost_usd")),
            estimated_cost_usd: finite(row.get("estimated_cost_usd")),
        })
    })?;
    Ok((costs, obj.next_last_id()?))
}

impl<T: HttpTransport> ClientCore<T> {
    /// The costs of `session_id` and every agent under it, in tree order, a thousand a page.
    pub async fn agent_costs(
        &self,
        session_id: &str,
    ) -> Result<Option<Vec<AgentCost>>, SessionError> {
        dispatched!(self, {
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
        })
    }

    async fn agent_cost_pages(&self, path: &str) -> Result<Vec<AgentCost>, AgentCostRead> {
        let mut costs = Vec::new();
        let mut after: Option<String> = None;
        loop {
            let first = after.is_none();
            let value = match self
                .get_json(path, &cursor_query(PAGE_SIZE, after.as_deref()))
                .await
            {
                Ok(value) => value,
                Err(SessionError::HttpStatus { status: 404 }) if first => {
                    return Err(AgentCostRead::Missing);
                }
                Err(error) if first => return Err(AgentCostRead::First(error)),
                Err(error) => return Err(AgentCostRead::Failed(error)),
            };
            let (page, next) = page_from(&value)
                .map_err(|detail| AgentCostRead::First(malformed(path)(detail)))?;
            costs.extend(page);
            match next {
                Some(next) if after.as_ref() != Some(&next) => after = Some(next),
                _ => return Ok(costs),
            }
        }
    }
}

enum AgentCostRead {
    Missing,
    First(SessionError),
    Failed(SessionError),
}

#[cfg(test)]
#[path = "agent_costs_tests.rs"]
mod tests;
