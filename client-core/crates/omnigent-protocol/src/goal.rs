//! Session goal reported by its native harness.
use crate::wire_enum::{impl_fns, pub_structs};
use serde::{Deserialize, Deserializer, Serialize};

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct SessionGoalObservation {
        source: String, reported_at: i64,
        #[serde(deserialize_with = "Option::deserialize")] goal: Option<SessionGoal>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct SessionGoal {
        objective: String, status: String, token_budget: Option<u64>,
        tokens_used: u64, time_used_seconds: u64,
        #[serde(skip)] can_pause: bool, #[serde(skip)] can_resume: bool,
    }
}

#[derive(Deserialize)]
struct WireSessionGoal {
    objective: String,
    status: String,
    token_budget: Option<u64>,
    #[serde(default, deserialize_with = "crate::field::null_as_default")]
    tokens_used: u64,
    #[serde(default, deserialize_with = "crate::field::null_as_default")]
    time_used_seconds: u64,
}

impl<'de> Deserialize<'de> for SessionGoal {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let wire = WireSessionGoal::deserialize(deserializer)?;
        Ok(Self::new(
            wire.objective,
            wire.status,
            wire.token_budget,
            wire.tokens_used,
            wire.time_used_seconds,
        ))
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
        #[must_use] pub fn new(
            objective: String, status: String, token_budget: Option<u64>,
            tokens_used: u64, time_used_seconds: u64,
        ) -> Self => {
            let can_pause = status == "active";
            let can_resume = matches!(status.as_str(), "paused" | "blocked" | "usageLimited");
            Self { objective, status, token_budget, tokens_used, time_used_seconds, can_pause, can_resume }
        };
        #[must_use] pub fn can_pause(&self) -> bool => self.status == "active";
        #[must_use] pub fn can_resume(&self) -> bool => matches!(self.status.as_str(), "paused" | "blocked" | "usageLimited");
    }
}
