//! Decision cards (elicitations) as typed records, and the responses the user can send.
//!
//! The card is built by `omnigent_core::decisions::Decision::from_request`, which fails
//! closed: anything it cannot render exactly is [`DecisionKind::Unsupported`].

use std::collections::{BTreeMap, HashMap};

use omnigent_core::decisions as core;
use omnigent_protocol::ElicitationAction;
use omnigent_protocol::ElicitationValue as CoreValue;

fn count(value: usize) -> u64 {
    u64::try_from(value).unwrap_or(u64::MAX)
}

/// One choice a form field offers.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FormOption {
    /// The value posted when chosen.
    pub value: String,
    /// What to show.
    pub label: String,
    /// Extra description.
    pub detail: String,
    /// What choosing it would look like (a mockup, code or a diagram), shown as written; empty
    /// when none.
    #[uniffi(default)]
    pub preview: String,
}

/// The native control a field needs.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FieldKind {
    /// Free text.
    Text,
    /// A number.
    Number,
    /// A whole number.
    Integer,
    /// A toggle.
    Boolean,
    /// One option.
    SingleChoice,
    /// Several options.
    MultipleChoice,
}

/// A format a text field's answer must match.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TextFormat {
    /// An email address.
    Email,
    /// An absolute URI.
    Uri,
    /// `YYYY-MM-DD`.
    Date,
    /// `YYYY-MM-DDTHH:MM:SS` with an offset or `Z`.
    DateTime,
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

/// A permission mode Claude can switch to.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PermissionMode {
    /// Asks before edits and commands.
    Default,
    /// Edits run without asking.
    AcceptEdits,
    /// Plans without changing anything.
    Plan,
    /// Nothing asks.
    BypassPermissions,
    /// Denies what would ask.
    DontAsk,
    /// A classifier decides.
    Auto,
}

/// One update a request offers to apply with an approval (a rule, a mode switch, directories).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PermissionSuggestion {
    /// What it does, in one sentence: "Allow Bash(npm test:*) in this project".
    pub label: String,
    /// It outlives this session (it is saved to settings).
    pub persists: bool,
}

/// Codex and Antigravity persistence scopes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PersistMode {
    /// For the rest of this session.
    Session,
    /// Persistently.
    Always,
}

/// A Codex command approval.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CommandApproval {
    /// The command line.
    pub command: String,
    /// Working directory.
    pub cwd: Option<String>,
    /// Why the agent wants to run it.
    pub reason: Option<String>,
}

/// Antigravity permission details.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AntigravityPermission {
    /// What Antigravity wants to do.
    pub action_description: Option<String>,
    /// The command prefix it offers to always allow.
    pub always_allow_pattern: Option<String>,
}

/// Where a verdict a native terminal must confirm stands.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum NativeDeliveryState {
    /// Waiting for a verdict.
    Ready,
    /// A verdict is on its way to the terminal; nothing more can be sent.
    Sending,
    /// The terminal never confirmed the verdict; only that verdict may be sent again.
    Unconfirmed,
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

/// What happens to a file an edit approval would change.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum EditKind {
    /// Created.
    Create,
    /// Parts of it change.
    Modify,
    /// Deleted.
    Delete,
    /// Written whole: created, or replaced without its old content being known.
    Write,
}

/// One file an edit approval would change. Never carries file contents.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EditedFile {
    /// The path as the agent reported it.
    pub path: String,
    /// What happens to it, when the request says.
    pub kind: Option<EditKind>,
    /// Lines added, when known.
    pub lines_added: Option<u32>,
    /// Lines removed, when known.
    pub lines_removed: Option<u32>,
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

/// The page for a browser handoff request.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BrowserHandoffPage {
    /// Whether this page runs on the agent machine.
    pub remote: bool,
    /// The backend's tab id within the session.
    pub tab_id: String,
}

/// One form answer.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum ElicitationValue {
    /// `null`.
    Null,
    /// A boolean.
    Bool {
        /// The value.
        value: bool,
    },
    /// An integer.
    Integer {
        /// The value.
        value: i64,
    },
    /// A non-integer number.
    Number {
        /// The value.
        value: f64,
    },
    /// Text.
    Text {
        /// The value.
        value: String,
    },
    /// Several choices.
    TextList {
        /// The values.
        values: Vec<String>,
    },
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
        fields: fields.into_iter().map(Into::into).collect(),
    };
    let values: BTreeMap<String, CoreValue> = values
        .into_iter()
        .map(|(key, value)| (key, value.into()))
        .collect();
    form.problem(&values).map(|problem| FormProblem {
        field_key: problem.field_key,
        message: problem.error.to_string(),
    })
}

/// A count from the host. On 64-bit hosts every `u64` fits; a larger one saturates.
fn size(value: u64) -> usize {
    usize::try_from(value).unwrap_or(usize::MAX)
}

impl From<FormOption> for core::FormOption {
    fn from(option: FormOption) -> Self {
        Self {
            value: option.value,
            label: option.label,
            detail: option.detail,
            preview: option.preview,
        }
    }
}

impl From<FieldKind> for core::FieldKind {
    fn from(kind: FieldKind) -> Self {
        match kind {
            FieldKind::Text => Self::Text,
            FieldKind::Number => Self::Number,
            FieldKind::Integer => Self::Integer,
            FieldKind::Boolean => Self::Boolean,
            FieldKind::SingleChoice => Self::SingleChoice,
            FieldKind::MultipleChoice => Self::MultipleChoice,
        }
    }
}

impl From<TextFormat> for core::TextFormat {
    fn from(format: TextFormat) -> Self {
        match format {
            TextFormat::Email => Self::Email,
            TextFormat::Uri => Self::Uri,
            TextFormat::Date => Self::Date,
            TextFormat::DateTime => Self::DateTime,
        }
    }
}

impl From<core::TextFormat> for TextFormat {
    fn from(format: core::TextFormat) -> Self {
        match format {
            core::TextFormat::Email => Self::Email,
            core::TextFormat::Uri => Self::Uri,
            core::TextFormat::Date => Self::Date,
            core::TextFormat::DateTime => Self::DateTime,
        }
    }
}

impl From<FormField> for core::FormField {
    fn from(field: FormField) -> Self {
        Self {
            key: field.key,
            title: field.title,
            detail: field.detail,
            kind: field.kind.into(),
            required: field.required,
            options: field.options.into_iter().map(Into::into).collect(),
            allows_custom: field.allows_custom,
            is_secret: field.is_secret,
            exact_text: field.exact_text,
            minimum: field.minimum,
            maximum: field.maximum,
            min_length: field.min_length.map(size),
            max_length: field.max_length.map(size),
            min_items: field.min_items.map(size),
            max_items: field.max_items.map(size),
            format: field.format.map(Into::into),
            default_value: field.default_value.map(Into::into),
            accepts_notes: field.accepts_notes,
        }
    }
}

impl From<core::FormOption> for FormOption {
    fn from(option: core::FormOption) -> Self {
        Self {
            value: option.value,
            label: option.label,
            detail: option.detail,
            preview: option.preview,
        }
    }
}

impl From<core::FieldKind> for FieldKind {
    fn from(kind: core::FieldKind) -> Self {
        match kind {
            core::FieldKind::Text => Self::Text,
            core::FieldKind::Number => Self::Number,
            core::FieldKind::Integer => Self::Integer,
            core::FieldKind::Boolean => Self::Boolean,
            core::FieldKind::SingleChoice => Self::SingleChoice,
            core::FieldKind::MultipleChoice => Self::MultipleChoice,
        }
    }
}

impl From<core::FormField> for FormField {
    fn from(field: core::FormField) -> Self {
        Self {
            key: field.key,
            title: field.title,
            detail: field.detail,
            kind: field.kind.into(),
            required: field.required,
            options: field.options.into_iter().map(Into::into).collect(),
            allows_custom: field.allows_custom,
            is_secret: field.is_secret,
            exact_text: field.exact_text,
            minimum: field.minimum,
            maximum: field.maximum,
            min_length: field.min_length.map(count),
            max_length: field.max_length.map(count),
            min_items: field.min_items.map(count),
            max_items: field.max_items.map(count),
            format: field.format.map(Into::into),
            default_value: field.default_value.map(Into::into),
            accepts_notes: field.accepts_notes,
        }
    }
}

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
                fields: form.fields.into_iter().map(Into::into).collect(),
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

impl From<core::PersistMode> for PersistMode {
    fn from(mode: core::PersistMode) -> Self {
        match mode {
            core::PersistMode::Session => Self::Session,
            core::PersistMode::Always => Self::Always,
        }
    }
}

impl From<PersistMode> for core::PersistMode {
    fn from(mode: PersistMode) -> Self {
        match mode {
            PersistMode::Session => Self::Session,
            PersistMode::Always => Self::Always,
        }
    }
}

impl From<core::PermissionMode> for PermissionMode {
    fn from(mode: core::PermissionMode) -> Self {
        match mode {
            core::PermissionMode::Default => Self::Default,
            core::PermissionMode::AcceptEdits => Self::AcceptEdits,
            core::PermissionMode::Plan => Self::Plan,
            core::PermissionMode::BypassPermissions => Self::BypassPermissions,
            core::PermissionMode::DontAsk => Self::DontAsk,
            core::PermissionMode::Auto => Self::Auto,
        }
    }
}

impl From<PermissionMode> for core::PermissionMode {
    fn from(mode: PermissionMode) -> Self {
        match mode {
            PermissionMode::Default => Self::Default,
            PermissionMode::AcceptEdits => Self::AcceptEdits,
            PermissionMode::Plan => Self::Plan,
            PermissionMode::BypassPermissions => Self::BypassPermissions,
            PermissionMode::DontAsk => Self::DontAsk,
            PermissionMode::Auto => Self::Auto,
        }
    }
}

impl From<core::FileChangeKind> for EditKind {
    fn from(kind: core::FileChangeKind) -> Self {
        match kind {
            core::FileChangeKind::Create => Self::Create,
            core::FileChangeKind::Modify => Self::Modify,
            core::FileChangeKind::Delete => Self::Delete,
            core::FileChangeKind::Write => Self::Write,
        }
    }
}

impl From<core::PermissionOptions> for PermissionOptions {
    fn from(options: core::PermissionOptions) -> Self {
        Self {
            allow_all_edits: options.allow_all_edits,
            allow_auto_mode: options.allow_auto_mode,
            permission_directories: options.permission_directories,
            remember_label: options
                .remember
                .as_ref()
                .map(|scope| scope.label().to_owned()),
            plan: options.plan,
            command: options.command.map(|command| CommandApproval {
                command: command.command,
                cwd: command.cwd,
                reason: command.reason,
            }),
            exec_policy_amendment: options.exec_policy_amendment,
            persist_modes: options.persist_modes.into_iter().map(Into::into).collect(),
            antigravity: options.antigravity.map(|agy| AntigravityPermission {
                action_description: agy.action_description,
                always_allow_pattern: agy.always_allow_pattern,
            }),
            file_changes: options
                .file_changes
                .into_iter()
                .map(|change| EditedFile {
                    path: change.path,
                    kind: change.kind.map(Into::into),
                    lines_added: change.lines_added,
                    lines_removed: change.lines_removed,
                })
                .collect(),
            suggestions: options
                .suggestions
                .iter()
                .map(|update| PermissionSuggestion {
                    label: update.label(),
                    persists: update.destination.persists(),
                })
                .collect(),
            plan_modes: options.plan_modes.into_iter().map(Into::into).collect(),
            native_delivery: options.native_delivery.map(Into::into),
        }
    }
}

impl From<core::NativeDelivery> for NativeDelivery {
    fn from(delivery: core::NativeDelivery) -> Self {
        Self {
            state: match delivery.state {
                core::NativeDeliveryState::Ready => NativeDeliveryState::Ready,
                core::NativeDeliveryState::Sending => NativeDeliveryState::Sending,
                core::NativeDeliveryState::Unconfirmed => NativeDeliveryState::Unconfirmed,
            },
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
        Self {
            id: card.id,
            carrying_session_id: card.carrying_session_id,
            target_session_id: card.target_session_id,
            title: card.title,
            detail: card.detail,
            message: card.message,
            tool_input: card.tool_input,
            kind: card.kind.into(),
            permissions: card.permissions.into(),
            phase: card.phase,
            policy_name: card.policy_name,
            accepts_feedback,
            answered,
            agent_keeps_working: card.agent_keeps_working,
            browser_handoff: card.browser_handoff.map(|page| BrowserHandoffPage {
                remote: page.remote,
                tab_id: page.tab_id,
            }),
        }
    }
}

impl From<ElicitationValue> for CoreValue {
    fn from(value: ElicitationValue) -> Self {
        match value {
            ElicitationValue::Null => Self::Null,
            ElicitationValue::Bool { value } => Self::Bool(value),
            ElicitationValue::Integer { value } => Self::Integer(value),
            ElicitationValue::Number { value } => Self::Number(value),
            ElicitationValue::Text { value } => Self::Text(value),
            ElicitationValue::TextList { values } => Self::TextList(values),
        }
    }
}

impl From<CoreValue> for ElicitationValue {
    fn from(value: CoreValue) -> Self {
        match value {
            CoreValue::Null => Self::Null,
            CoreValue::Bool(value) => Self::Bool { value },
            CoreValue::Integer(value) => Self::Integer { value },
            CoreValue::Number(value) => Self::Number { value },
            CoreValue::Text(value) => Self::Text { value },
            CoreValue::TextList(values) => Self::TextList { values },
        }
    }
}

fn core_values(values: HashMap<String, ElicitationValue>) -> BTreeMap<String, CoreValue> {
    values
        .into_iter()
        .map(|(key, value)| (key, value.into()))
        .collect()
}

impl From<DecisionResponse> for core::DecisionResponse {
    fn from(response: DecisionResponse) -> Self {
        match response {
            DecisionResponse::Approve => Self::Approve,
            DecisionResponse::Decline => Self::Decline,
            DecisionResponse::Cancel => Self::Cancel,
            DecisionResponse::Answer { value } => Self::Answer(value),
            DecisionResponse::Form { values } => Self::Form(core_values(values)),
            DecisionResponse::FormWithNotes { values, notes } => Self::FormWithNotes {
                values: core_values(values),
                notes: notes.into_iter().collect(),
            },
            DecisionResponse::ApproveAllEdits => Self::ApproveAllEdits,
            DecisionResponse::ApproveAutoMode => Self::ApproveAutoMode,
            DecisionResponse::ApproveDirectories => Self::ApproveDirectories,
            DecisionResponse::ApproveRemembering => Self::ApproveRemembering,
            DecisionResponse::ApproveCommandPolicy { policy } => Self::ApproveCommandPolicy(policy),
            DecisionResponse::ApprovePersist { mode } => Self::ApprovePersist(mode.into()),
            DecisionResponse::ApproveSuggestions => Self::ApproveSuggestions,
            DecisionResponse::ApprovePlanMode { mode } => Self::ApprovePlanMode(mode.into()),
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
        let mut title = core::FormField::new("title", "PR title", core::FieldKind::Text);
        title.max_length = Some(5);
        let pr = core::FormField::new("pr", "PR", core::FieldKind::Integer);
        let fields: Vec<FormField> = vec![pr.into(), title.into()];
        let problem = validate_form(
            fields.clone(),
            HashMap::from([
                ("pr".to_owned(), ElicitationValue::Integer { value: 7 }),
                (
                    "title".to_owned(),
                    ElicitationValue::Text {
                        value: "Too long".to_owned(),
                    },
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
                ("pr".to_owned(), ElicitationValue::Integer { value: 7 }),
                (
                    "title".to_owned(),
                    ElicitationValue::Text {
                        value: "Fix".to_owned(),
                    },
                ),
            ]),
        );
        assert_eq!(valid, None);
    }
}
