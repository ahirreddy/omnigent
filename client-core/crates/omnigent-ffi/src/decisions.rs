//! Decision cards (elicitations) as typed records, and the responses the user can send.
//!
//! The card is built by `omnigent_core::decisions::Decision::from_request`, which fails
//! closed: anything it cannot render exactly is [`DecisionKind::Unsupported`].

use std::collections::{BTreeMap, HashMap};

use omnigent_core::decisions as core;
pub use omnigent_core::decisions::{
    AntigravityPermission, BrowserHandoff as BrowserHandoffPage, CommandApproval, FieldKind,
    FileChange as EditedFile, FileChangeKind as EditKind, FormOption, NativeDeliveryState,
    PermissionMode, PersistMode, TextFormat,
};
use omnigent_protocol::ElicitationAction;
pub use omnigent_protocol::ElicitationValue;

use crate::macros::{bidi_struct_from, map_struct, map_vec};

fn count(value: usize) -> u64 {
    u64::try_from(value).unwrap_or(u64::MAX)
}

/// One form field.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FormField {
    /// The `content` key.
    pub key: String,
    /// Label.
    pub title: String,
    /// Help text.
    pub detail: String,
    /// The control.
    pub kind: FieldKind,
    /// Must be answered.
    pub required: bool,
    /// Offered choices.
    pub options: Vec<FormOption>,
    /// A free-text answer is allowed besides the options.
    pub allows_custom: bool,
    /// Render as a secure field.
    pub is_secret: bool,
    /// An editor: the text exactly as typed, empty included, is the answer.
    #[uniffi(default)]
    pub exact_text: bool,
    /// Lowest number.
    pub minimum: Option<f64>,
    /// Highest number.
    pub maximum: Option<f64>,
    /// Shortest text.
    pub min_length: Option<u64>,
    /// Longest text.
    pub max_length: Option<u64>,
    /// Fewest choices.
    pub min_items: Option<u64>,
    /// Most choices.
    pub max_items: Option<u64>,
    /// The format a text answer must match.
    #[uniffi(default)]
    pub format: Option<TextFormat>,
    /// The answer to start with; always a valid answer.
    #[uniffi(default)]
    pub default_value: Option<ElicitationValue>,
    /// The answer may carry a note, sent with `DecisionResponse::FormWithNotes`.
    #[uniffi(default)]
    pub accepts_notes: bool,
}

/// What a card asks for.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum DecisionKind {
    /// Approve or decline, plus the card's permission options.
    Approval,
    /// One answer from `options`, posted under `answer_key`.
    Choice {
        /// The `content` key.
        answer_key: String,
        /// The answers, in schema order.
        options: Vec<String>,
    },
    /// A typed form.
    Form {
        /// The fields, in order.
        fields: Vec<FormField>,
    },
    /// A page to complete, then Done (`Approve`) or `Decline`. Open it only when the user asks.
    ExternalPage {
        /// The safe `http(s)` page.
        url: String,
    },
    /// Cannot be answered natively.
    Unsupported {
        /// Why, for display.
        reason: String,
        /// A safe `http(s)` page the user may open explicitly. Never open it automatically.
        external_url: Option<String>,
    },
}

/// One update a request offers to apply with an approval (a rule, a mode switch, directories).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PermissionSuggestion {
    /// What it does, in one sentence: "Allow Bash(npm test:*) in this project".
    pub label: String,
    /// It outlives this session (it is saved to settings).
    pub persists: bool,
}

/// The verdict a native terminal is still delivering (Kiro).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DeliveredVerdict {
    /// Approved.
    Accept,
    /// Rejected.
    Decline,
    /// Dismissed.
    Cancel,
}

/// A native terminal applies the verdict and confirms it, so the card stays pending until it
/// does.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NativeDelivery {
    /// Where delivery stands.
    pub state: NativeDeliveryState,
    /// The delivery attempt; a new one means the last answer was never confirmed.
    pub attempt: String,
    /// The verdict being delivered, when one was sent.
    pub verdict: Option<DeliveredVerdict>,
}

/// Permission choices the request advertises beyond approve and decline. A response that uses
/// one the card does not offer is rejected.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PermissionOptions {
    /// Offer "approve and allow all edits".
    pub allow_all_edits: bool,
    /// Offer "approve and switch to auto mode".
    pub allow_auto_mode: bool,
    /// The directory scope offered for the session.
    pub permission_directories: Vec<String>,
    /// The "don't ask again" scope label.
    pub remember_label: Option<String>,
    /// The plan under review.
    pub plan: Option<String>,
    /// Codex command details.
    pub command: Option<CommandApproval>,
    /// The command policy the user may approve, exactly as offered.
    pub exec_policy_amendment: Option<Vec<String>>,
    /// Offered persistence modes.
    pub persist_modes: Vec<PersistMode>,
    /// Antigravity details.
    pub antigravity: Option<AntigravityPermission>,
    /// The files the gated edit would change, in request order; empty when the request is not an
    /// edit or does not say.
    pub file_changes: Vec<EditedFile>,
    /// The updates the request suggests, offered together as one choice
    /// (`DecisionResponse::ApproveSuggestions`); empty when none, or when another choice covers
    /// them.
    #[uniffi(default)]
    pub suggestions: Vec<PermissionSuggestion>,
    /// The modes approving the plan may switch to (`DecisionResponse::ApprovePlanMode`).
    #[uniffi(default)]
    pub plan_modes: Vec<PermissionMode>,
    /// A native terminal confirms the verdict.
    #[uniffi(default)]
    pub native_delivery: Option<NativeDelivery>,
}

/// A decision card. A pending card is never hidden.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct DecisionCard {
    /// The elicitation id.
    pub id: String,
    /// The session whose stream or snapshot carried the card.
    pub carrying_session_id: String,
    /// The session to resolve on (a child's id for a mirrored card).
    pub target_session_id: String,
    /// Headline.
    pub title: String,
    /// Body text: the message, the tool input and any other details, joined.
    pub detail: String,
    /// The agent's or policy's message on its own, when sent.
    pub message: Option<String>,
    /// The gated tool call's input formatted for display, when the card shows it.
    pub tool_input: Option<String>,
    /// What it asks for.
    pub kind: DecisionKind,
    /// Extra approval choices.
    pub permissions: PermissionOptions,
    /// The policy phase, when sent.
    pub phase: Option<String>,
    /// The policy name, when sent.
    pub policy_name: Option<String>,
    /// A decline can carry feedback the agent receives (`DeclineWithFeedback`).
    pub accepts_feedback: bool,
    /// The user answered locally and the server has not confirmed yet.
    pub answered: bool,
    /// The agent keeps working while the card waits (a non-blocking question), so the card does
    /// not mean the agent is waiting for you.
    #[uniffi(default)]
    pub agent_keeps_working: bool,
    /// The session-owned page where this user task takes place.
    #[uniffi(default)]
    pub browser_handoff: Option<BrowserHandoffPage>,
}

/// What the user chose.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum DecisionResponse {
    /// Accept a binary approval.
    Approve,
    /// Decline a binary approval.
    Decline,
    /// Dismiss any answerable card without a choice.
    Cancel,
    /// One of a choice card's options.
    Answer {
        /// The option.
        value: String,
    },
    /// Values for a form, keyed by field key.
    Form {
        /// The answers.
        values: HashMap<String, ElicitationValue>,
    },
    /// Values for a form plus notes on fields that `accepts_notes`, keyed by field key.
    FormWithNotes {
        /// The answers.
        values: HashMap<String, ElicitationValue>,
        /// The notes; blank ones are left out.
        notes: HashMap<String, String>,
    },
    /// Accept and allow all edits.
    ApproveAllEdits,
    /// Accept and switch to auto mode.
    ApproveAutoMode,
    /// Accept and allow the offered directories.
    ApproveDirectories,
    /// Accept and don't ask again.
    ApproveRemembering,
    /// Accept with the offered command policy, exactly as offered.
    ApproveCommandPolicy {
        /// The policy.
        policy: Vec<String>,
    },
    /// Accept with persistence.
    ApprovePersist {
        /// The mode.
        mode: PersistMode,
    },
    /// Accept and apply every suggested update.
    ApproveSuggestions,
    /// Approve the plan and switch to one of its `plan_modes`.
    ApprovePlanMode {
        /// The mode.
        mode: PermissionMode,
    },
    /// Decline with feedback for the agent, on a card that `accepts_feedback`. Must not be blank.
    DeclineWithFeedback {
        /// The feedback.
        feedback: String,
    },
}

/// The first problem with a form's answers, from [`validate_form`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FormProblem {
    /// The key of the field it is about; `None` when it concerns no field (an unknown key).
    pub field_key: Option<String>,
    /// What is wrong, for display.
    pub message: String,
}

/// Checks `values` against a form card's `fields` with the core's validator: the same check
/// resolving the card runs, with the field the first problem is about. `None` when valid.
#[uniffi::export]
#[allow(
    clippy::implicit_hasher,
    reason = "UniFFI maps records to HashMap with the default hasher"
)]
pub fn validate_form(
    fields: Vec<FormField>,
    values: HashMap<String, ElicitationValue>,
) -> Option<FormProblem> {
    let form = core::DecisionForm {
        fields: map_vec(fields),
    };
    let values: BTreeMap<String, ElicitationValue> = values.into_iter().collect();
    form.problem(&values).map(|problem| FormProblem {
        field_key: problem.field_key,
        message: problem.error.to_string(),
    })
}

/// A count from the host. On 64-bit hosts every `u64` fits; a larger one saturates.
fn size(value: u64) -> usize {
    usize::try_from(value).unwrap_or(usize::MAX)
}

bidi_struct_from!(FormField, core::FormField {
    same: [
        key, title, detail, kind, required, options, allows_custom, is_secret, exact_text,
        minimum, maximum, format, default_value, accepts_notes,
    ],
    to_b(field): {
        min_length: field.min_length.map(size),
        max_length: field.max_length.map(size),
        min_items: field.min_items.map(size),
        max_items: field.max_items.map(size),
    },
    to_a(field): {
        min_length: field.min_length.map(count),
        max_length: field.max_length.map(count),
        min_items: field.min_items.map(count),
        max_items: field.max_items.map(count),
    },
});

impl From<core::DecisionKind> for DecisionKind {
    fn from(kind: core::DecisionKind) -> Self {
        match kind {
            core::DecisionKind::Approval => Self::Approval,
            core::DecisionKind::Choice {
                answer_key,
                options,
            } => Self::Choice {
                answer_key,
                options,
            },
            core::DecisionKind::Form(form) => Self::Form {
                fields: map_vec(form.fields),
            },
            core::DecisionKind::ExternalPage { url } => Self::ExternalPage { url },
            core::DecisionKind::Unsupported {
                reason,
                external_url,
            } => Self::Unsupported {
                reason: reason.to_string(),
                external_url,
            },
        }
    }
}

impl From<core::PermissionOptions> for PermissionOptions {
    fn from(options: core::PermissionOptions) -> Self {
        map_struct!(options => Self {
            same: [
                allow_all_edits, allow_auto_mode, permission_directories, plan, command,
                exec_policy_amendment, persist_modes, antigravity, file_changes, plan_modes,
            ],
            opt_into: [native_delivery],
            set: {
                remember_label: options
                    .remember
                    .as_ref()
                    .map(|scope| scope.label().to_owned()),
                suggestions: options
                    .suggestions
                    .iter()
                    .map(|update| PermissionSuggestion {
                        label: update.label(),
                        persists: update.destination.persists(),
                    })
                    .collect(),
            },
        })
    }
}

impl From<core::NativeDelivery> for NativeDelivery {
    fn from(delivery: core::NativeDelivery) -> Self {
        Self {
            state: delivery.state,
            attempt: delivery.attempt,
            verdict: match delivery.action {
                Some(ElicitationAction::Accept) => Some(DeliveredVerdict::Accept),
                Some(ElicitationAction::Decline) => Some(DeliveredVerdict::Decline),
                Some(ElicitationAction::Cancel) => Some(DeliveredVerdict::Cancel),
                Some(ElicitationAction::Unknown { .. }) | None => None,
            },
        }
    }
}

impl DecisionCard {
    /// The card for a reducer decision carried by `session_id`.
    pub(crate) fn from_reducer(
        decision: &omnigent_core::reducer::Decision,
        session_id: &str,
    ) -> Self {
        Self::from_core(
            core::Decision::from_request(&decision.request, session_id),
            decision.answered,
        )
    }

    /// The card for a core decision; `answered` when the user answered it locally.
    pub(crate) fn from_core(card: core::Decision, answered: bool) -> Self {
        let accepts_feedback = card.accepts_feedback();
        map_struct!(card => Self {
            same: [
                id, carrying_session_id, target_session_id, title, detail, message, tool_input,
                phase, policy_name, agent_keeps_working, browser_handoff,
            ],
            into: [kind, permissions],
            set: {
                accepts_feedback: accepts_feedback,
                answered: answered,
            },
        })
    }
}

impl From<DecisionResponse> for core::DecisionResponse {
    fn from(response: DecisionResponse) -> Self {
        match response {
            DecisionResponse::Approve => Self::Approve,
            DecisionResponse::Decline => Self::Decline,
            DecisionResponse::Cancel => Self::Cancel,
            DecisionResponse::Answer { value } => Self::Answer(value),
            DecisionResponse::Form { values } => Self::Form(values.into_iter().collect()),
            DecisionResponse::FormWithNotes { values, notes } => Self::FormWithNotes {
                values: values.into_iter().collect(),
                notes: notes.into_iter().collect(),
            },
            DecisionResponse::ApproveAllEdits => Self::ApproveAllEdits,
            DecisionResponse::ApproveAutoMode => Self::ApproveAutoMode,
            DecisionResponse::ApproveDirectories => Self::ApproveDirectories,
            DecisionResponse::ApproveRemembering => Self::ApproveRemembering,
            DecisionResponse::ApproveCommandPolicy { policy } => Self::ApproveCommandPolicy(policy),
            DecisionResponse::ApprovePersist { mode } => Self::ApprovePersist(mode),
            DecisionResponse::ApproveSuggestions => Self::ApproveSuggestions,
            DecisionResponse::ApprovePlanMode { mode } => Self::ApprovePlanMode(mode),
            DecisionResponse::DeclineWithFeedback { feedback } => {
                Self::DeclineWithFeedback(feedback)
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validate_form_returns_the_field_key_with_the_problem() {
        let mut title = core::FormField::new("title", "PR title", FieldKind::Text);
        title.max_length = Some(5);
        let pr = core::FormField::new("pr", "PR", FieldKind::Integer);
        let fields: Vec<FormField> = vec![pr.into(), title.into()];
        let problem = validate_form(
            fields.clone(),
            HashMap::from([
                ("pr".to_owned(), ElicitationValue::Integer(7)),
                (
                    "title".to_owned(),
                    ElicitationValue::Text("Too long".to_owned()),
                ),
            ]),
        );
        assert_eq!(
            problem,
            Some(FormProblem {
                field_key: Some("title".to_owned()),
                message: "PR title allows at most 5 characters.".to_owned(),
            })
        );
        let valid = validate_form(
            fields,
            HashMap::from([
                ("pr".to_owned(), ElicitationValue::Integer(7)),
                ("title".to_owned(), ElicitationValue::Text("Fix".to_owned())),
            ]),
        );
        assert_eq!(valid, None);
    }
}
