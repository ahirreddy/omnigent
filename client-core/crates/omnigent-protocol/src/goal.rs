//! Session goal reported by its native harness.
use crate::wire_enum::{impl_fns, pub_structs};
use serde::{Deserialize, Serialize};
pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct SessionGoalObservation {
        source: String, reported_at: i64,
        #[serde(deserialize_with = "Option::deserialize")] goal: Option<SessionGoal>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct SessionGoal {
        objective: String, status: String, token_budget: Option<u64>,
        #[serde(default, deserialize_with = "crate::field::null_as_default")] tokens_used: u64,
        #[serde(default, deserialize_with = "crate::field::null_as_default")] time_used_seconds: u64,
    }
}
impl SessionGoalObservation {
    #[must_use]
    pub const fn newest<'a>(
        known: Option<&'a Self>,
        incoming: Option<&'a Self>,
    ) -> Option<&'a Self> {
        match (known, incoming) {
            (Some(prev), Some(next)) if prev.reported_at >= next.reported_at => known,
            (_, Some(_)) => incoming,
            (_, None) => known,
        }
    }
}
impl_fns! {
    SessionGoal {
        #[must_use] pub fn can_pause(&self) -> bool => self.status == "active";
        #[must_use] pub fn can_resume(&self) -> bool => matches!(self.status.as_str(), "paused" | "blocked" | "usageLimited");
    }
}
