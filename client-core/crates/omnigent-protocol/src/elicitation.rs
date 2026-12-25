//! Elicitation (decision request) wire models.

use std::collections::BTreeMap;

use serde::{Deserialize, Deserializer, Serialize};
use serde_json::{Map, Value};

use crate::error::{DecodeError, FromWire, decode_as};
use crate::wire_enum::{eq_structs, pub_structs, wire_enum, wire_structs};

wire_enum! {
    pub enum ElicitationMode { Form = "form", Url = "url" }
    pub enum ElicitationAction { Accept = "accept", Decline = "decline", Cancel = "cancel" }
    pub enum ResolvedReason { Unanswered = "unanswered" }
    pub enum ElicitationLookupStatus { Pending = "pending", Resolved = "resolved" }
    pub enum NativeResolution { Unanswered = "unanswered", Confirmed = "confirmed" }
}

const fn default_mode() -> ElicitationMode {
    ElicitationMode::Form
}

eq_structs! {
    pub struct ElicitationParams {
        #[serde(default = "default_mode")] mode: ElicitationMode,
        opt message: String,
        #[serde(default, rename = "requestedSchema", skip_serializing_if = "Option::is_none")] requested_schema: Option<Value>,
        opt { url: String, phase: String, policy_name: String, content_preview: String, target_session_id: String },
        #[serde(flatten)] extra: Map<String, Value>,
    }
    pub struct ElicitationResolved {
        req elicitation_id: String, opt { action: ElicitationAction, reason: ResolvedReason },
    }
    pub struct ElicitationLookup {
        req status: ElicitationLookupStatus,
        opt { message: String, phase: String, policy_name: String, content_preview: String, resolution: NativeResolution },
        #[serde(flatten)] extra: Map<String, Value>,
    }
}

wire_structs! {
    pub struct ElicitationResult {
        req action: ElicitationAction, opt content: BTreeMap<String, ElicitationValue>,
        #[serde(default, rename = "_meta", skip_serializing_if = "Option::is_none")] meta: Option<Map<String, Value>>,
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Serialize)]
    pub struct ElicitationRequest {
        elicitation_id: String,
        #[serde(skip_serializing_if = "Option::is_none")] method: Option<String>,
        params: ElicitationParams,
    }
}

impl ElicitationRequest {
    #[must_use]
    pub fn target_session<'a>(&'a self, carrying_session: &'a str) -> &'a str {
        self.params
            .target_session_id
            .as_deref()
            .filter(|t| !t.is_empty())
            .unwrap_or(carrying_session)
    }
}

#[derive(Deserialize)]
struct RawRequest {
    elicitation_id: String,
    #[serde(default)]
    method: Option<String>,
    params: Value,
}

impl FromWire for ElicitationRequest {
    fn from_value(value: Value) -> Result<Self, DecodeError> {
        const CONTEXT: &str = "elicitation request";
        if !value.is_object() {
            return Err(DecodeError::NotAnObject {
                context: CONTEXT.to_owned(),
            });
        }
        let raw: RawRequest = decode_as(value, || CONTEXT.to_owned())?;
        if raw.elicitation_id.is_empty() {
            return Err(DecodeError::missing(CONTEXT, "elicitation_id"));
        }
        if !raw.params.is_object() {
            return Err(DecodeError::NotAnObject {
                context: format!("{CONTEXT} params"),
            });
        }
        Ok(Self {
            elicitation_id: raw.elicitation_id,
            method: raw.method,
            params: decode_as(raw.params, || format!("{CONTEXT} params"))?,
        })
    }
}

impl<'de> Deserialize<'de> for ElicitationRequest {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        Self::from_value(Value::deserialize(deserializer)?).map_err(serde::de::Error::custom)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum ElicitationResolution {
    Answered(ElicitationAction),
    Unanswered,
    AnsweredElsewhere,
    Other { reason: String },
}

impl ElicitationResolved {
    #[must_use]
    pub fn resolution(&self) -> ElicitationResolution {
        match (&self.action, &self.reason) {
            (Some(action), _) => ElicitationResolution::Answered(action.clone()),
            (None, Some(ResolvedReason::Unanswered)) => ElicitationResolution::Unanswered,
            (None, Some(ResolvedReason::Unknown { value })) => ElicitationResolution::Other {
                reason: value.clone(),
            },
            (None, None) => ElicitationResolution::AnsweredElsewhere,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
#[serde(untagged)]
pub enum ElicitationValue {
    Null,
    Bool(#[cfg_attr(feature = "uniffi", uniffi(name = "value"))] bool),
    Integer(#[cfg_attr(feature = "uniffi", uniffi(name = "value"))] i64),
    Number(#[cfg_attr(feature = "uniffi", uniffi(name = "value"))] f64),
    Text(#[cfg_attr(feature = "uniffi", uniffi(name = "value"))] String),
    TextList(#[cfg_attr(feature = "uniffi", uniffi(name = "values"))] Vec<String>),
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_support::all_fixtures;
    use serde_json::json;

    #[test]
    fn fixtures_and_resolution_round_trip() {
        let mut count = 0;
        for (path, mut stack) in all_fixtures() {
            while let Some(v) = stack.pop() {
                match v {
                    Value::Object(m) => {
                        if m.contains_key("elicitation_id") && m.contains_key("params") {
                            let req = ElicitationRequest::from_value(Value::Object(m.clone()))
                                .unwrap_or_else(|e| panic!("{path}: {e}"));
                            assert_ne!(req.elicitation_id, "");
                            count += 1;
                        }
                        stack.extend(m.into_values());
                    }
                    Value::Array(a) => stack.extend(a),
                    _ => {}
                }
            }
        }
        assert!(count >= 40);
        let raw = json!({"elicitation_id": "p1", "params": {"command": "c", "requestedSchema": "r", "target_session_id": "ch"}});
        let req = ElicitationRequest::from_value(raw).unwrap();
        assert_eq!(
            (&req.params.mode, req.target_session("p")),
            (&ElicitationMode::Form, "ch")
        );
        for bad in [
            json!({"elicitation_id": "", "params": {}}),
            json!({"elicitation_id": "e", "params": "x"}),
            json!(["e"]),
        ] {
            assert!(ElicitationRequest::from_value(bad).is_err());
        }
        for (s, want) in [
            (
                r#"{"elicitation_id":"e","action":"cancel"}"#,
                ElicitationResolution::Answered(ElicitationAction::Cancel),
            ),
            (
                r#"{"elicitation_id":"e","reason":"unanswered"}"#,
                ElicitationResolution::Unanswered,
            ),
            (
                r#"{"elicitation_id":"e","reason":"x"}"#,
                ElicitationResolution::Other { reason: "x".into() },
            ),
            (
                r#"{"elicitation_id":"e"}"#,
                ElicitationResolution::AnsweredElsewhere,
            ),
        ] {
            assert_eq!(
                serde_json::from_str::<ElicitationResolved>(s)
                    .unwrap()
                    .resolution(),
                want
            );
        }
    }
}
