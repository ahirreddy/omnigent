//! Elicitation (decision request) wire models.

use std::collections::BTreeMap;

use serde::{Deserialize, Deserializer, Serialize};
use serde_json::{Map, Value};

use crate::error::{DecodeError, FromWire, decode_as};
use crate::wire_enum::{pub_enums, pub_structs, wire_enum, wire_structs};

wire_enum! {
    /// `params.mode`.
    pub enum ElicitationMode {
        Form = "form" => "`form`: answer in the app (the server default).",
        Url = "url" => "`url`: complete on a confirmation page.",
    }
    /// The answer to an elicitation (`ElicitationResult.action`, `response.elicitation_resolved`).
    pub enum ElicitationAction {
        Accept = "accept" => "`accept`.",
        Decline = "decline" => "`decline`.",
        Cancel = "cancel" => "`cancel`.",
    }
    /// `response.elicitation_resolved.reason`.
    pub enum ResolvedReason {
        Unanswered = "unanswered" => "`unanswered`: the request ended without an answer.",
    }
    /// `status` of `GET /v1/sessions/{id}/elicitations/{eid}`.
    pub enum ElicitationLookupStatus {
        Pending = "pending" => "`pending`.",
        Resolved = "resolved" => "`resolved`.",
    }
    /// `resolution` of a resolved native elicitation lookup.
    pub enum NativeResolution {
        Unanswered = "unanswered" => "`unanswered`.",
        Confirmed = "confirmed" => "`confirmed`.",
    }
}

const fn default_mode() -> ElicitationMode {
    ElicitationMode::Form
}

wire_structs! {
    /// `ElicitationRequestParams` (extra fields allowed).
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct ElicitationParams {
        /// `form` when absent.
        #[serde(default = "default_mode")]
        mode: ElicitationMode,
        opt message: String => "The question or approval prompt.",
        /// The JSON schema of the requested answer, as sent.
        #[serde(default, rename = "requestedSchema", skip_serializing_if = "Option::is_none")]
        requested_schema: Option<Value>,
        opt url: String => "The confirmation page for `url` mode.",
        opt phase: String => "Policy phase.",
        opt policy_name: String => "Policy name.",
        opt content_preview: String => "A preview of the content under review.",
        opt target_session_id: String => "For a card mirrored from a child session: the session to resolve on.",
        /// Every other key, as sent.
        #[serde(flatten)]
        extra: Map<String, Value>,
    }
    /// `response.elicitation_resolved`.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct ElicitationResolved {
        req elicitation_id: String => "The exact id of the request this retires.",
        opt action: ElicitationAction => "The answer, when one was given.",
        opt reason: ResolvedReason => "Why it ended without an answer.",
    }
    /// The body of `POST /v1/sessions/{id}/elicitations/{eid}/resolve` (`ElicitationResult`).
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct ElicitationResult {
        req action: ElicitationAction => "The answer.",
        opt content: BTreeMap<String, ElicitationValue> => "Flat answers keyed by question or field id.",
        /// MCP `_meta`.
        #[serde(default, rename = "_meta", skip_serializing_if = "Option::is_none")]
        meta: Option<Map<String, Value>>,
    }
    /// `GET /v1/sessions/{id}/elicitations/{eid}`.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct ElicitationLookup {
        req status: ElicitationLookupStatus => "Pending or resolved.",
        opt message: String => "Prompt (pending only).",
        opt phase: String => "Policy phase (pending only).",
        opt policy_name: String => "Policy name (pending only).",
        opt content_preview: String => "Content preview (pending only).",
        opt resolution: NativeResolution => "How a native request was cleared (resolved only).",
        /// Other keys, for example `native_delivery`, `permission_directories`.
        #[serde(flatten)]
        extra: Map<String, Value>,
    }
}

pub_structs! {
    /// A pending decision: `response.elicitation_request`, or one `SessionResponse.pending_elicitations` entry.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize)]
    pub struct ElicitationRequest {
        pub elicitation_id: String => "Correlation id.",
        #[serde(skip_serializing_if = "Option::is_none")] pub method: Option<String> => "`elicitation/create`.",
        pub params: ElicitationParams => "The request.",
    }
}

impl ElicitationRequest {
    /// The session the answer must be posted to: `params.target_session_id`, else `carrying_session`.
    #[must_use]
    pub fn target_session<'a>(&'a self, carrying_session: &'a str) -> &'a str {
        self.params
            .target_session_id
            .as_deref()
            .filter(|target| !target.is_empty())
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

pub_enums! {
    /// How a resolved elicitation ended.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    pub enum ElicitationResolution {
        Answered(ElicitationAction) => "Answered with this action.",
        Unanswered => "Ended without an answer (`reason: \"unanswered\"`).",
        AnsweredElsewhere => "Neither field: answered outside this client.",
        Other { reason: String => "The reason as sent." } => "A reason this client does not know.",
    }
}

impl ElicitationResolved {
    /// How the request ended.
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

pub_enums! {
    /// One answer value: MCP's flat `str | int | float | bool | list[str] | null`.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    #[serde(untagged)]
    pub enum ElicitationValue {
        Null => "`null`.",
        Bool(#[cfg_attr(feature = "uniffi", uniffi(name = "value"))] bool) => "A boolean.",
        Integer(#[cfg_attr(feature = "uniffi", uniffi(name = "value"))] i64) => "An integer.",
        Number(#[cfg_attr(feature = "uniffi", uniffi(name = "value"))] f64) => "A non-integer number.",
        Text(#[cfg_attr(feature = "uniffi", uniffi(name = "value"))] String) => "A string.",
        TextList(#[cfg_attr(feature = "uniffi", uniffi(name = "values"))] Vec<String>) => "A list of strings (multi-select).",
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;
    use crate::test_support::all_fixtures;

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
