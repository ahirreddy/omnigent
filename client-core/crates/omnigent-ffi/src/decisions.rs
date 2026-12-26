//! Decision cards (elicitations) as typed records and user responses.

use std::collections::{BTreeMap, HashMap};

use omnigent_core::decisions as core;
pub use omnigent_core::decisions::{
    AntigravityPermission, BrowserHandoff as BrowserHandoffPage, CommandApproval, DecisionResponse,
    DeliveredVerdict, FieldKind, FileChange as EditedFile, FileChangeKind as EditKind, FormField,
    FormOption, NativeDelivery, NativeDeliveryState, PermissionMode, PersistMode, TextFormat,
};
pub use omnigent_protocol::ElicitationValue;

use crate::macros::{enum_from, export_fns, ffi_enums, ffi_records, map_struct, struct_from};

ffi_records! {
    [Clone, PartialEq, Eq]
    pub struct PermissionSuggestion { label: String, persists: bool }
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
}

export_fns! {
    #[allow(clippy::implicit_hasher, reason = "UniFFI maps records to HashMap with the default hasher")]
    fn validate_form(fields: Vec<FormField>, values: HashMap<String, ElicitationValue>) -> Option<FormProblem> => {
        let (form, values) = (core::DecisionForm { fields }, values.into_iter().collect::<BTreeMap<_, _>>());
        form.problem(&values).map(|p| FormProblem { field_key: p.field_key, message: p.error.to_string() })
    };
}

struct_from! {
    core::PermissionOptions => PermissionOptions {
        same: [
            allow_all_edits, allow_auto_mode, permission_directories, plan, command,
            exec_policy_amendment, persist_modes, antigravity, file_changes, plan_modes,
            native_delivery,
        ],
        set(o): {
            remember_label: o.remember.as_ref().map(|s| s.label().to_owned()),
            suggestions: o.suggestions.iter()
                .map(|u| PermissionSuggestion { label: u.label(), persists: u.destination.persists() })
                .collect(),
        },
    };
}

enum_from! {
    core::DecisionKind => DecisionKind {
        unit: [Approval],
        S::Choice { answer_key, options } => Self::Choice { answer_key, options },
        S::Form(form) => Self::Form { fields: form.fields },
        S::ExternalPage { url } => Self::ExternalPage { url },
        S::Unsupported { reason, external_url } => Self::Unsupported { reason: reason.to_string(), external_url },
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
