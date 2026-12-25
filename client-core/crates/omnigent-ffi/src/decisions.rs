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

use crate::macros::{
    bidi_struct_from, enum_from, export_fns, ffi_enums, ffi_records, map_struct, map_vec,
    struct_from, u64_of, usize_of,
};

ffi_records! {
    [Clone, PartialEq]
    pub struct FormField {
        key: String, title: String, detail: String, kind: FieldKind, required: bool,
        options: Vec<FormOption>, allows_custom: bool, is_secret: bool, ?exact_text: bool,
        minimum: Option<f64>, maximum: Option<f64>, min_length: Option<u64>, max_length: Option<u64>,
        min_items: Option<u64>, max_items: Option<u64>, ?format: Option<TextFormat>,
        ?default_value: Option<ElicitationValue>, ?accepts_notes: bool,
    }
    [Clone, PartialEq, Eq]
    pub struct PermissionSuggestion { label: String, persists: bool }
    [Clone, PartialEq, Eq]
    pub struct NativeDelivery {
        state: NativeDeliveryState, attempt: String, verdict: Option<DeliveredVerdict>,
    }
    [Clone, PartialEq, Eq]
    pub struct PermissionOptions {
        allow_all_edits: bool, allow_auto_mode: bool, permission_directories: Vec<String>,
        remember_label: Option<String>, plan: Option<String>, command: Option<CommandApproval>,
        exec_policy_amendment: Option<Vec<String>>, persist_modes: Vec<PersistMode>,
        antigravity: Option<AntigravityPermission>, file_changes: Vec<EditedFile>,
        ?suggestions: Vec<PermissionSuggestion>, ?plan_modes: Vec<PermissionMode>,
        ?native_delivery: Option<NativeDelivery>,
    }
    [Clone, PartialEq]
    pub struct DecisionCard {
        id: String, carrying_session_id: String, target_session_id: String,
        title: String, detail: String, message: Option<String>, tool_input: Option<String>,
        kind: DecisionKind, permissions: PermissionOptions, phase: Option<String>,
        policy_name: Option<String>, accepts_feedback: bool, answered: bool,
        ?agent_keeps_working: bool, ?browser_handoff: Option<BrowserHandoffPage>,
    }
    [Clone, PartialEq, Eq]
    pub struct FormProblem { field_key: Option<String>, message: String }
}

ffi_enums! {
    [Clone, PartialEq]
    pub enum DecisionKind {
        Approval,
        Choice { answer_key: String, options: Vec<String> },
        Form { fields: Vec<FormField> },
        ExternalPage { url: String },
        Unsupported { reason: String, external_url: Option<String> },
    }
    [Clone, Copy, PartialEq, Eq]
    pub enum DeliveredVerdict { Accept, Decline, Cancel }
    [Clone, PartialEq]
    pub enum DecisionResponse {
        Approve, Decline, Cancel,
        Answer { value: String },
        Form { values: HashMap<String, ElicitationValue> },
        FormWithNotes { values: HashMap<String, ElicitationValue>, notes: HashMap<String, String> },
        ApproveAllEdits, ApproveAutoMode, ApproveDirectories, ApproveRemembering,
        ApproveCommandPolicy { policy: Vec<String> },
        ApprovePersist { mode: PersistMode },
        ApproveSuggestions,
        ApprovePlanMode { mode: PermissionMode },
        DeclineWithFeedback { feedback: String },
    }
}

export_fns! {
    #[allow(clippy::implicit_hasher, reason = "UniFFI maps records to HashMap with the default hasher")]
    fn validate_form(fields: Vec<FormField>, values: HashMap<String, ElicitationValue>) -> Option<FormProblem> => {
        let (form, values) = (core::DecisionForm { fields: map_vec(fields) }, values.into_iter().collect::<BTreeMap<_, _>>());
        form.problem(&values).map(|p| FormProblem { field_key: p.field_key, message: p.error.to_string() })
    };
}

bidi_struct_from! {
    FormField, core::FormField {
        same: [
            key, title, detail, kind, required, options, allows_custom, is_secret, exact_text,
            minimum, maximum, format, default_value, accepts_notes,
        ],
        to_b(f): {
            min_length: f.min_length.map(usize_of), max_length: f.max_length.map(usize_of),
            min_items: f.min_items.map(usize_of), max_items: f.max_items.map(usize_of),
        },
        to_a(f): {
            min_length: f.min_length.map(u64_of), max_length: f.max_length.map(u64_of),
            min_items: f.min_items.map(u64_of), max_items: f.max_items.map(u64_of),
        },
    };
}

struct_from! {
    core::PermissionOptions => PermissionOptions {
        same: [
            allow_all_edits, allow_auto_mode, permission_directories, plan, command,
            exec_policy_amendment, persist_modes, antigravity, file_changes, plan_modes,
        ],
        opt_into: [native_delivery],
        set(o): {
            remember_label: o.remember.as_ref().map(|s| s.label().to_owned()),
            suggestions: o.suggestions.iter()
                .map(|u| PermissionSuggestion { label: u.label(), persists: u.destination.persists() })
                .collect(),
        },
    };
    core::NativeDelivery => NativeDelivery {
        same: [state, attempt],
        set(d): {
            verdict: match d.action {
                Some(ElicitationAction::Accept) => Some(DeliveredVerdict::Accept),
                Some(ElicitationAction::Decline) => Some(DeliveredVerdict::Decline),
                Some(ElicitationAction::Cancel) => Some(DeliveredVerdict::Cancel),
                Some(ElicitationAction::Unknown { .. }) | None => None,
            },
        },
    };
}

enum_from! {
    core::DecisionKind => DecisionKind {
        unit: [Approval],
        S::Choice { answer_key, options } => Self::Choice { answer_key, options },
        S::Form(form) => Self::Form { fields: map_vec(form.fields) },
        S::ExternalPage { url } => Self::ExternalPage { url },
        S::Unsupported { reason, external_url } => Self::Unsupported { reason: reason.to_string(), external_url },
    };
    DecisionResponse => core::DecisionResponse {
        unit: [Approve, Decline, Cancel, ApproveAllEdits, ApproveAutoMode, ApproveDirectories, ApproveRemembering, ApproveSuggestions],
        S::Answer { value } => Self::Answer(value),
        S::Form { values } => Self::Form(values.into_iter().collect()),
        S::FormWithNotes { values, notes } => Self::FormWithNotes {
            values: values.into_iter().collect(), notes: notes.into_iter().collect(),
        },
        S::ApproveCommandPolicy { policy } => Self::ApproveCommandPolicy(policy),
        S::ApprovePersist { mode } => Self::ApprovePersist(mode),
        S::ApprovePlanMode { mode } => Self::ApprovePlanMode(mode),
        S::DeclineWithFeedback { feedback } => Self::DeclineWithFeedback(feedback),
    };
}

impl DecisionCard {
    pub(crate) fn from_reducer(d: &omnigent_core::reducer::Decision, session_id: &str) -> Self {
        Self::from_core(
            core::Decision::from_request(&d.request, session_id),
            d.answered,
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
            vars: [accepts_feedback, answered],
        })
    }
}
