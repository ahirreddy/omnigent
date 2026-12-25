//! A session goal reported by its native harness.

use crate::wire_enum::pub_structs;
use serde::{Deserialize, Serialize};

pub_structs! {
    /// A harness-confirmed goal. A present observation with a null goal confirms a clear.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct SessionGoalObservation {
        pub source: String => "The reporting harness.",
        pub reported_at: i64 => "Observation time in microseconds.",
        #[serde(deserialize_with = "Option::deserialize")] pub goal: Option<SessionGoal> => "A missing field is malformed. Only an explicit null confirms a clear.",
    }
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

pub_structs! {
    /// A session goal as the harness reports it.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct SessionGoal {
        pub objective: String => "What the agent works toward.",
        pub status: String => "The harness's status, for example `active`, `paused` or `budgetLimited`.",
        pub token_budget: Option<u64> => "The token cap, when set.",
        #[serde(default, deserialize_with = "crate::field::null_as_default")] pub tokens_used: u64 => "Tokens spent on the goal.",
        #[serde(default, deserialize_with = "crate::field::null_as_default")] pub time_used_seconds: u64 => "Seconds spent on the goal.",
    }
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
