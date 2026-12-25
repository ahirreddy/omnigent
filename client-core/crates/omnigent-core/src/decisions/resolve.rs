//! Answers: a [`DecisionResponse`] is checked against its [`Decision`] and becomes the MCP `ElicitationResult`, then the resolve request, and the host's result is mapped back.

use std::collections::BTreeMap;

use omnigent_protocol::{ElicitationAction, ElicitationResult, ElicitationValue};
use serde_json::{Map, Value, json};

use super::form::AnswerError;
use super::{
    Decision, DecisionForm, DecisionKind, NativeDeliveryState, PermissionMode, PersistMode,
    UnsupportedReason,
};
use crate::attachments::policy::is_identifier;
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::errors::HostedAuthError;
use crate::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};
use crate::macros::{pub_enums, pub_structs};

pub_enums! {
    /// What the user chose.
    #[derive(Debug, Clone, PartialEq)]
    pub enum DecisionResponse {
        Approve => "Accept a binary approval, or say a page card's page is done.",
        Decline => "Decline any answerable card.",
        Cancel => "Dismiss any answerable card without an explicit choice (MCP `cancel`).",
        Answer(String) => "One of a [`DecisionKind::Choice`]'s options.",
        Form(BTreeMap<String, ElicitationValue>) => "Values for a [`DecisionKind::Form`], keyed by field key.",
        FormWithNotes {
            values: BTreeMap<String, ElicitationValue> => "The answers, as for [`DecisionResponse::Form`].",
            notes: BTreeMap<String, String> => "The notes.",
        } => "Values for a form, plus notes on fields that [accept them](super::FormField::accepts_notes), keyed by field key.",
        ApproveAllEdits => "Accept and allow all edits (`allow_all_edits`).",
        ApproveAutoMode => "Accept and switch to auto mode (`allow_auto_mode`).",
        ApproveDirectories => "Accept and allow the offered directories (`permission_directories`).",
        ApproveRemembering => "Accept and don't ask again for the remember scope.",
        ApproveCommandPolicy(Vec<String>) => "Accept with the offered Codex command policy, which must match exactly.",
        ApprovePersist(PersistMode) => "Accept with Codex or Antigravity persistence.",
        ApproveSuggestions => "Accept and apply every update the request suggests ([`PermissionOptions::suggestions`](super::PermissionOptions::suggestions)).",
        ApprovePlanMode(PermissionMode) => "Approve the plan and switch to one of its [`plan_modes`](super::PermissionOptions::plan_modes).",
        DeclineWithFeedback(String) => "Decline with feedback the agent receives, on a card that [accepts it](Decision::accepts_feedback).",
    }
    /// Why an answer cannot be sent. Nothing was sent.
    #[derive(Debug, Clone, PartialEq, thiserror::Error)]
    pub enum DecisionError {
        #[error("This request is no longer available.")] NotFound { decision_id: String => "The id asked for." } => "The session shows no card with this id.",
        #[error("This request has already been answered.")] AlreadyResolved { decision_id: String => "The id." } => "The card was already answered here, or the server resolved it.",
        #[error("You have read-only access to this session.")] ReadOnly => "The session is read-only for this user.",
        #[error("{0}")] Unsupported(UnsupportedReason) => "The card cannot be answered natively.",
        #[error("Choose a valid response for this request.")] NotOffered => "The answer is not one the card offered.",
        #[error("{0}")] InvalidAnswer(AnswerError) => "A form answer that fails validation.",
        #[error("invalid identifier {value:?}")] InvalidIdentifier { value: String => "The value." } => "A session or elicitation id that cannot be a path segment.",
    }
    /// Which route carries the answer. Both resolve through the same server helper.
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
    pub enum ResolveRoute {
        #[default] Dedicated => "`POST /v1/sessions/{target}/elicitations/{id}/resolve` with the `ElicitationResult`.",
        ApprovalEvent => "`POST /v1/sessions/{target}/events` with `{type: \"approval\", data: {elicitation_id, ...}}`.",
    }
}

pub_structs! {
    /// A validated answer, ready to send.
    #[derive(Debug, Clone, PartialEq)]
    pub struct ResolveRequest {
        pub session_id: String => "The session to post to: the card's target, which may be a child of the viewed session.",
        pub elicitation_id: String => "The elicitation id.",
        pub result: ElicitationResult => "The MCP result.",
    }
}

const fn accept(content: BTreeMap<String, ElicitationValue>) -> ElicitationResult {
    ElicitationResult {
        action: ElicitationAction::Accept,
        content: Some(content),
        meta: None,
    }
}

const fn bare(action: ElicitationAction) -> ElicitationResult {
    ElicitationResult {
        action,
        content: None,
        meta: None,
    }
}

fn one(key: &str, value: ElicitationValue) -> BTreeMap<String, ElicitationValue> {
    BTreeMap::from([(key.to_owned(), value)])
}

fn command_policy_content(
    amendment: &[String],
    fingerprint: Option<&str>,
) -> BTreeMap<String, ElicitationValue> {
    let Some(fingerprint) = fingerprint else {
        return one(
            "execpolicy_amendment",
            ElicitationValue::TextList(amendment.to_vec()),
        );
    };
    BTreeMap::from([
        ("remember".to_owned(), ElicitationValue::Bool(true)),
        (
            "request_fingerprint".to_owned(),
            ElicitationValue::Text(fingerprint.to_owned()),
        ),
    ])
}

const fn require(offered: bool) -> Result<(), DecisionError> {
    if offered {
        Ok(())
    } else {
        Err(DecisionError::NotOffered)
    }
}

impl Decision {
    /// The MCP result for `response`, if the card offered it.
    /// # Errors
    /// [`DecisionError::Unsupported`] for a card that cannot be answered natively, [`DecisionError::NotOffered`] for a response kind the card did not offer, and [`DecisionError::InvalidAnswer`] for form values that fail validation.
    pub fn result_for(
        &self,
        response: &DecisionResponse,
    ) -> Result<ElicitationResult, DecisionError> {
        let mut result = self.verdict_for(response)?;
        let Some(delivery) = &self.permissions.native_delivery else {
            return Ok(result);
        };
        match delivery.state {
            NativeDeliveryState::Ready => {}
            // The terminal is applying a verdict already; the server ignores another.
            NativeDeliveryState::Sending => return Err(DecisionError::NotOffered),
            // Only the verdict the terminal never confirmed may be sent again.
            NativeDeliveryState::Unconfirmed => require(
                matches!(
                    response,
                    DecisionResponse::Approve
                        | DecisionResponse::Decline
                        | DecisionResponse::Cancel
                ) && delivery.action.as_ref() == Some(&result.action),
            )?,
        }
        result.meta.get_or_insert_with(Map::new).insert(
            "native_delivery_attempt".to_owned(),
            Value::String(delivery.attempt.clone()),
        );
        Ok(result)
    }

    fn verdict_for(&self, response: &DecisionResponse) -> Result<ElicitationResult, DecisionError> {
        if let DecisionKind::Unsupported { reason, .. } = &self.kind {
            return Err(DecisionError::Unsupported(reason.clone()));
        }
        // A page card answers like a binary approval once the user is done with the page. A
        // choice or form has no bare accept: it is accepted only with its answers.
        let is_binary = matches!(
            self.kind,
            DecisionKind::Approval | DecisionKind::ExternalPage { .. }
        );
        match response {
            DecisionResponse::Approve => {
                require(is_binary)?;
                Ok(bare(ElicitationAction::Accept))
            }
            DecisionResponse::Decline => Ok(bare(ElicitationAction::Decline)),
            DecisionResponse::Cancel => Ok(bare(ElicitationAction::Cancel)),
            DecisionResponse::Answer(answer) => match &self.kind {
                DecisionKind::Choice {
                    answer_key,
                    options,
                } if options.contains(answer) => Ok(accept(one(
                    answer_key,
                    ElicitationValue::Text(answer.clone()),
                ))),
                _ => Err(DecisionError::NotOffered),
            },
            DecisionResponse::Form(values) => {
                let form = self.form().ok_or(DecisionError::NotOffered)?;
                Ok(accept(form_content(form, values)?))
            }
            DecisionResponse::FormWithNotes { values, notes } => {
                let form = self.form().ok_or(DecisionError::NotOffered)?;
                let content = form_content(form, values)?;
                let notes = form_notes(form, notes)?;
                Ok(ElicitationResult {
                    meta: (!notes.is_empty())
                        .then(|| Map::from_iter([("notes".to_owned(), Value::Object(notes))])),
                    ..accept(content)
                })
            }
            permission => {
                require(self.kind == DecisionKind::Approval)?;
                self.permission_result(permission)
            }
        }
    }

    fn permission_result(
        &self,
        response: &DecisionResponse,
    ) -> Result<ElicitationResult, DecisionError> {
        let permissions = &self.permissions;
        let require_flag = |offered: bool, key: &str| {
            require(offered)?;
            Ok(accept(one(key, ElicitationValue::Bool(true))))
        };
        match response {
            DecisionResponse::ApproveAllEdits => {
                require_flag(permissions.allow_all_edits, "allow_all_edits")
            }
            DecisionResponse::ApproveAutoMode => {
                require_flag(permissions.allow_auto_mode, "allow_auto_mode")
            }
            DecisionResponse::ApproveDirectories => require_flag(
                !permissions.permission_directories.is_empty(),
                "allow_directories",
            ),
            DecisionResponse::ApproveRemembering => {
                require_flag(permissions.remember.is_some(), "remember")
            }
            DecisionResponse::ApproveSuggestions => {
                require_flag(!permissions.suggestions.is_empty(), "apply_suggestions")
            }
            DecisionResponse::ApproveCommandPolicy(amendment) => {
                require(
                    !amendment.is_empty()
                        && permissions.exec_policy_amendment.as_ref() == Some(amendment),
                )?;
                Ok(accept(command_policy_content(
                    amendment,
                    permissions.approval_request_fingerprint.as_deref(),
                )))
            }
            DecisionResponse::ApprovePersist(mode) => {
                require(permissions.offers_persist(*mode))?;
                Ok(ElicitationResult {
                    meta: Some(Map::from_iter([(
                        "persist".to_owned(),
                        Value::String(mode.as_str().to_owned()),
                    )])),
                    ..bare(ElicitationAction::Accept)
                })
            }
            DecisionResponse::DeclineWithFeedback(feedback) => {
                let feedback = feedback.trim();
                require(self.accepts_feedback() && !feedback.is_empty())?;
                Ok(ElicitationResult {
                    content: Some(one("feedback", ElicitationValue::Text(feedback.to_owned()))),
                    ..bare(ElicitationAction::Decline)
                })
            }
            DecisionResponse::ApprovePlanMode(mode) => {
                require(self.is_plan_review() && permissions.plan_modes.contains(mode))?;
                Ok(accept(one(
                    "plan_mode",
                    ElicitationValue::Text(mode.as_str().to_owned()),
                )))
            }
            _ => Err(DecisionError::NotOffered),
        }
    }

    /// The validated request for `response`, posted to the card's target session.
    /// # Errors
    /// See [`Decision::result_for`], plus [`DecisionError::InvalidIdentifier`] for an id that cannot be a path segment.
    pub fn resolve_request(
        &self,
        response: &DecisionResponse,
    ) -> Result<ResolveRequest, DecisionError> {
        for value in [&self.id, &self.target_session_id] {
            if !is_identifier(value) {
                return Err(DecisionError::InvalidIdentifier {
                    value: value.clone(),
                });
            }
        }
        Ok(ResolveRequest {
            session_id: self.target_session_id.clone(),
            elicitation_id: self.id.clone(),
            result: self.result_for(response)?,
        })
    }
}

fn form_content(
    form: &DecisionForm,
    values: &BTreeMap<String, ElicitationValue>,
) -> Result<BTreeMap<String, ElicitationValue>, DecisionError> {
    form.validate(values)
        .map_err(DecisionError::InvalidAnswer)?;
    Ok(values
        .iter()
        .filter(|(_, value)| **value != ElicitationValue::Null)
        .map(|(key, value)| (key.clone(), value.clone()))
        .collect())
}

fn form_notes(
    form: &DecisionForm,
    notes: &BTreeMap<String, String>,
) -> Result<Map<String, Value>, DecisionError> {
    let mut kept = Map::new();
    for (key, note) in notes {
        require(
            form.fields
                .iter()
                .any(|field| &field.key == key && field.accepts_notes),
        )?;
        let note = note.trim();
        if !note.is_empty() {
            kept.insert(key.clone(), Value::String(note.to_owned()));
        }
    }
    Ok(kept)
}

fn encode_failed(error: &serde_json::Error) -> ResolveError {
    ResolveError::Encode {
        message: error.to_string(),
    }
}

fn approval_event_body(result: Value, elicitation_id: &str) -> Result<Value, ResolveError> {
    let Value::Object(mut data) = result else {
        return Err(ResolveError::Encode {
            message: format!("expected an object result, got {result}"),
        });
    };
    data.insert(
        "elicitation_id".to_owned(),
        Value::String(elicitation_id.to_owned()),
    );
    Ok(json!({"type": "approval", "data": data}))
}

impl ResolveRequest {
    /// The JSON body for `route`.
    /// # Errors
    /// [`ResolveError::Encode`] when the result cannot be encoded (for example a non-finite number).
    pub fn body(&self, route: ResolveRoute) -> Result<Value, ResolveError> {
        let result = serde_json::to_value(&self.result).map_err(|error| encode_failed(&error))?;
        match route {
            ResolveRoute::Dedicated => Ok(result),
            ResolveRoute::ApprovalEvent => approval_event_body(result, &self.elicitation_id),
        }
    }

    /// The HTTP request for `route` on `endpoint`, with the org header and, when given, the bearer.
    /// # Errors
    /// [`ResolveError::Endpoint`] for a path or bearer the endpoint rejects; [`ResolveError::Encode`] as for [`ResolveRequest::body`].
    pub fn http_request(
        &self,
        endpoint: &ServerEndpoint,
        bearer: Option<&SecretString>,
        route: ResolveRoute,
    ) -> Result<HttpRequest, ResolveError> {
        let path = match route {
            ResolveRoute::Dedicated => format!(
                "/v1/sessions/{}/elicitations/{}/resolve",
                self.session_id, self.elicitation_id
            ),
            ResolveRoute::ApprovalEvent => format!("/v1/sessions/{}/events", self.session_id),
        };
        let body = serde_json::to_vec(&self.body(route)?).map_err(|error| encode_failed(&error))?;
        let mut request = endpoint
            .request_with("POST", &path, &[], "application/json", bearer)
            .map_err(ResolveError::Endpoint)?;
        request
            .headers
            .push(HttpHeader::new("Content-Type", "application/json"));
        request.body = Some(body);
        Ok(request)
    }
}

/// The server accepted the answer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ResolveAcknowledgement {
    /// The 2xx status (202 from both routes).
    pub status: u16,
}

pub_enums! {
    /// Why a resolve did not succeed.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum ResolveError {
        #[error("{0}")] Endpoint(HostedAuthError) => "The request could not be built.",
        #[error("could not encode the answer: {message}")] Encode { message: String => "Encoder detail." } => "The result could not be encoded.",
        #[error("the answer may or may not have been delivered: {message}")] Uncertain { message: String => "What happened." } => "The outcome is unknown (no response, or a 5xx): the answer may have been delivered.",
        #[error("the server redirected the answer (HTTP {status})")] Redirect { status: u16 => "The 3xx status." } => "A redirect, which is never followed.",
        #[error("not signed in")] Unauthorized => "HTTP 401: the caller must drop the connection and ask for sign-in again.",
        #[error("not allowed to answer requests in this session")] Forbidden => "HTTP 403: no edit permission on the target session.",
        #[error("this session is no longer available")] SessionNotFound => "HTTP 404: the target session does not exist.",
        #[error("the server rejected the answer with HTTP {status}: {body}")] Rejected {
            status: u16 => "The status.",
            body: String => "Response body, decoded lossily.",
        } => "Any other 4xx: the server refused the answer.",
    }
}

/// Maps the host's result for [`ResolveRequest::http_request`].
/// # Errors
/// See [`ResolveError`].
pub fn resolve_response(
    result: Result<HttpResponse, TransportError>,
) -> Result<ResolveAcknowledgement, ResolveError> {
    let response = result.map_err(|error| ResolveError::Uncertain {
        message: error.to_string(),
    })?;
    match response.status {
        status @ 200..=299 => Ok(ResolveAcknowledgement { status }),
        status @ 300..=399 => Err(ResolveError::Redirect { status }),
        401 => Err(ResolveError::Unauthorized),
        403 => Err(ResolveError::Forbidden),
        404 => Err(ResolveError::SessionNotFound),
        status @ 400..=499 => Err(ResolveError::Rejected {
            status,
            body: String::from_utf8_lossy(&response.body).into_owned(),
        }),
        status => Err(ResolveError::Uncertain {
            message: format!("HTTP {status}"),
        }),
    }
}

#[cfg(test)]
mod tests {
    use omnigent_protocol::FromWire;
    use serde_json::{Value, json};

    use super::*;

    #[test]
    fn non_permission_encode_and_approval_body() {
        let req = omnigent_protocol::ElicitationRequest::from_value(
            json!({"elicitation_id": "request", "params": {}}),
        )
        .unwrap();
        let dec = Decision::from_request(&req, "session");
        for resp in [
            DecisionResponse::Approve,
            DecisionResponse::Decline,
            DecisionResponse::Cancel,
            DecisionResponse::Answer("a".into()),
            DecisionResponse::Form(BTreeMap::new()),
        ] {
            assert_eq!(dec.permission_result(&resp), Err(DecisionError::NotOffered));
        }
        let err = serde_json::from_str::<Value>("{").unwrap_err();
        assert_eq!(
            encode_failed(&err),
            ResolveError::Encode {
                message: err.to_string()
            }
        );
        assert_eq!(
            approval_event_body(json!({"action": "accept"}), "e1"),
            Ok(json!({"type": "approval", "data": {"action": "accept", "elicitation_id": "e1"}}))
        );
        assert_eq!(
            approval_event_body(json!(7), "e1"),
            Err(ResolveError::Encode {
                message: "expected an object result, got 7".into()
            })
        );
    }
}
