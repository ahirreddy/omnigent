//! Decision cards (elicitations) as typed records and user responses.

use std::collections::{BTreeMap, HashMap};

use omnigent_core::decisions as core;
pub use omnigent_core::decisions::{
    AntigravityPermission, BrowserHandoff as BrowserHandoffPage, CommandApproval, FieldKind,
    FileChange as EditedFile, FileChangeKind as EditKind, FormOption, NativeDeliveryState,
    PermissionMode, PersistMode, TextFormat,
};
use omnigent_protocol::ElicitationAction;
pub use omnigent_protocol::ElicitationValue;

use crate::macros::{bidi_struct_from, export_fns, ffi_records, map_struct, map_vec, struct_from};

fn count(value: usize) -> u64 {
    u64::try_from(value).unwrap_or(u64::MAX)
}

fn size(value: u64) -> usize {
    usize::try_from(value).unwrap_or(usize::MAX)
}

ffi_records! {
    /// One form field.
    [Clone, PartialEq]
    pub struct FormField {
        key: String, title: String, detail: String, kind: FieldKind, required: bool,
        options: Vec<FormOption>, allows_custom: bool, is_secret: bool,
        #[uniffi(default)] exact_text: bool,
        minimum: Option<f64>, maximum: Option<f64>,
        min_length: Option<u64>, max_length: Option<u64>,
        min_items: Option<u64>, max_items: Option<u64>,
        #[uniffi(default)] format: Option<TextFormat>,
        #[uniffi(default)] default_value: Option<ElicitationValue>,
        #[uniffi(default)] accepts_notes: bool,
    }
    /// One update a request offers to apply with an approval.
    [Clone, PartialEq, Eq]
    pub struct PermissionSuggestion { label: String, persists: bool }
    /// Native terminal verdict delivery status.
    [Clone, PartialEq, Eq]
    pub struct NativeDelivery {
        state: NativeDeliveryState, attempt: String, verdict: Option<DeliveredVerdict>,
    }
    /// Extra approval choices advertised by a decision request.
    [Clone, PartialEq, Eq]
    pub struct PermissionOptions {
        allow_all_edits: bool, allow_auto_mode: bool, permission_directories: Vec<String>,
        remember_label: Option<String>, plan: Option<String>, command: Option<CommandApproval>,
        exec_policy_amendment: Option<Vec<String>>, persist_modes: Vec<PersistMode>,
        antigravity: Option<AntigravityPermission>, file_changes: Vec<EditedFile>,
        #[uniffi(default)] suggestions: Vec<PermissionSuggestion>,
        #[uniffi(default)] plan_modes: Vec<PermissionMode>,
        #[uniffi(default)] native_delivery: Option<NativeDelivery>,
    }
    /// A pending or locally answered decision card.
    [Clone, PartialEq]
    pub struct DecisionCard {
        id: String, carrying_session_id: String, target_session_id: String,
        title: String, detail: String, message: Option<String>, tool_input: Option<String>,
        kind: DecisionKind, permissions: PermissionOptions,
        phase: Option<String>, policy_name: Option<String>,
        accepts_feedback: bool, answered: bool,
        #[uniffi(default)] agent_keeps_working: bool,
        #[uniffi(default)] browser_handoff: Option<BrowserHandoffPage>,
    }
    /// The first validation problem found in a form response.
    [Clone, PartialEq, Eq]
    pub struct FormProblem { field_key: Option<String>, message: String }
}

/// What a decision card asks for.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror core decision kinds")]
pub enum DecisionKind {
    Approval,
    Choice {
        answer_key: String,
        options: Vec<String>,
    },
    Form {
        fields: Vec<FormField>,
    },
    ExternalPage {
        url: String,
    },
    Unsupported {
        reason: String,
        external_url: Option<String>,
    },
}

/// The verdict a native terminal is still delivering.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror elicitation actions")]
pub enum DeliveredVerdict {
    Accept,
    Decline,
    Cancel,
}

/// What the user chose for a decision card.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror core decision responses")]
pub enum DecisionResponse {
    Approve,
    Decline,
    Cancel,
    Answer {
        value: String,
    },
    Form {
        values: HashMap<String, ElicitationValue>,
    },
    FormWithNotes {
        values: HashMap<String, ElicitationValue>,
        notes: HashMap<String, String>,
    },
    ApproveAllEdits,
    ApproveAutoMode,
    ApproveDirectories,
    ApproveRemembering,
    ApproveCommandPolicy {
        policy: Vec<String>,
    },
    ApprovePersist {
        mode: PersistMode,
    },
    ApproveSuggestions,
    ApprovePlanMode {
        mode: PermissionMode,
    },
    DeclineWithFeedback {
        feedback: String,
    },
}

export_fns! {
    /// Checks `values` against a form card's `fields`, returning the first problem if invalid.
    #[allow(
        clippy::implicit_hasher,
        reason = "UniFFI maps records to HashMap with the default hasher"
    )]
    fn validate_form(
        fields: Vec<FormField>,
        values: HashMap<String, ElicitationValue>,
    ) -> Option<FormProblem> => {
        let form = core::DecisionForm { fields: map_vec(fields) };
        let values: BTreeMap<String, ElicitationValue> = values.into_iter().collect();
        form.problem(&values).map(|problem| FormProblem {
            field_key: problem.field_key,
            message: problem.error.to_string(),
        })
    };
}

bidi_struct_from!(FormField, core::FormField {
    same: [
        key, title, detail, kind, required, options, allows_custom, is_secret, exact_text,
        minimum, maximum, format, default_value, accepts_notes,
    ],
    to_b(field): {
        min_length: field.min_length.map(size), max_length: field.max_length.map(size),
        min_items: field.min_items.map(size), max_items: field.max_items.map(size),
    },
    to_a(field): {
        min_length: field.min_length.map(count), max_length: field.max_length.map(count),
        min_items: field.min_items.map(count), max_items: field.max_items.map(count),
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

struct_from!(core::PermissionOptions => PermissionOptions {
    same: [
        allow_all_edits, allow_auto_mode, permission_directories, plan, command,
        exec_policy_amendment, persist_modes, antigravity, file_changes, plan_modes,
    ],
    opt_into: [native_delivery],
    set(options): {
        remember_label: options.remember.as_ref().map(|scope| scope.label().to_owned()),
        suggestions: options
            .suggestions
            .iter()
            .map(|update| PermissionSuggestion {
                label: update.label(),
                persists: update.destination.persists(),
            })
            .collect(),
    },
});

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
    pub(crate) fn from_reducer(
        decision: &omnigent_core::reducer::Decision,
        session_id: &str,
    ) -> Self {
        Self::from_core(
            core::Decision::from_request(&decision.request, session_id),
            decision.answered,
        )
    }

    pub(crate) fn from_core(card: core::Decision, answered: bool) -> Self {
        let accepts_feedback = card.accepts_feedback();
        map_struct!(card => Self {
            same: [
                id, carrying_session_id, target_session_id, title, detail, message, tool_input,
                phase, policy_name, agent_keeps_working, browser_handoff,
            ],
            into: [kind, permissions],
            set: { accepts_feedback: accepts_feedback, answered: answered },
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
