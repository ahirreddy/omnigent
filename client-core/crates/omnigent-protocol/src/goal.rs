//! A session goal reported by its native harness.

use serde::{Deserialize, Serialize};

/// A harness-confirmed goal. A present observation with a null goal confirms a clear.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionGoalObservation {
    /// The reporting harness.
    pub source: String,
    /// Observation time in microseconds.
    pub reported_at: i64,
    /// A missing field is malformed. Only an explicit null confirms a clear.
    #[serde(deserialize_with = "Option::deserialize")]
    pub goal: Option<SessionGoal>,
}

impl SessionGoalObservation {
    /// Retains the newest observation across snapshots and stream deliveries.
    #[must_use]
    pub const fn newest<'a>(
        known: Option<&'a Self>,
        incoming: Option<&'a Self>,
    ) -> Option<&'a Self> {
        match (known, incoming) {
            (Some(previous), Some(next)) if previous.reported_at >= next.reported_at => known,
            (_, Some(_)) => incoming,
            (_, None) => known,
        }
    }
}

/// A session goal as the harness reports it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionGoal {
    /// What the agent works toward.
    pub objective: String,
    /// The harness's status, for example `active`, `paused` or `budgetLimited`.
    pub status: String,
    /// The token cap, when set.
    pub token_budget: Option<u64>,
    /// Tokens spent on the goal.
    #[serde(default, deserialize_with = "crate::field::null_as_default")]
    pub tokens_used: u64,
    /// Seconds spent on the goal.
    #[serde(default, deserialize_with = "crate::field::null_as_default")]
    pub time_used_seconds: u64,
}

impl SessionGoal {
    /// The user can pause it.
    #[must_use]
    pub fn can_pause(&self) -> bool {
        self.status == "active"
    }

    /// The user can resume it.
    #[must_use]
    pub fn can_resume(&self) -> bool {
        matches!(self.status.as_str(), "paused" | "blocked" | "usageLimited")
    }
}
