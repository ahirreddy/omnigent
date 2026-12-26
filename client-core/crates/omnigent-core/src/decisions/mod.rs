//! Decision (elicitation) cards: elicitation schema to typed form to resolve body.

mod changes;
pub mod form;
pub mod ledger;
mod partial_json;
pub mod permission_updates;
pub mod resolve;
mod text_format;

use omnigent_protocol::{ElicitationAction, ElicitationMode, ElicitationRequest};
use serde_json::{Map, Value, json};
use url::Url;

use crate::macros::{
    build, choose, enum_table, lut, methods, pub_consts, pub_enums, pub_structs, str_table, table,
};
pub use changes::{FileChange, FileChangeKind};
pub use form::{
    AnswerError, DecisionForm, FieldKind, FormError, FormField, FormOption, FormProblem,
};
pub use ledger::{
    DecisionEntry, DecisionEventOutcome, DecisionState, MAX_RETIRED_IDS, RequestOutcome,
    ResolvedOutcome, SessionDecisions,
};
pub use permission_updates::{
    PermissionMode, PermissionRule, PermissionUpdate, RuleBehavior, UpdateChange, UpdateDestination,
};
pub use resolve::{
    DecisionError, DecisionResponse, ResolveAcknowledgement, ResolveError, ResolveRequest,
    ResolveRoute, resolve_response,
};
pub use text_format::TextFormat;

pub_consts! {
    const AGY_PERMISSION_PHASE: &str = "agy_permission";
    const ASK_USER_QUESTION_CALL: &str = "AskUserQuestion(";
    const PRE_TOOL_USE_PHASE: &str = "pre_tool_use";
    const FEEDBACK_POLICIES: [&str; 2] = ["claude_native_permission", "devin_native_permission"];
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq)] pub enum DecisionKind {
        Approval, Choice { answer_key: String, options: Vec<String> }, Form(DecisionForm), ExternalPage { url: String },
        Unsupported { reason: UnsupportedReason, external_url: Option<String> }
    }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum UnsupportedReason {
        #[error("This form's schema is not a JSON object, so the app cannot show its fields. Continue in the web app.")] NonObjectSchema,
        #[error("The app cannot show this form exactly: {0}. Continue in the web app.")] Schema(FormError),
        #[error("The app cannot show this question exactly: {0}. Continue in the web app.")] Question(FormError),
        #[error("This request's page address is not a plain http or https link, so the app will not open it. Continue in the web app.")] UnsafeConfirmationUrl,
        #[error("This request asks you to open a page but did not say which. Continue in the web app.")] MissingConfirmationUrl,
        #[error("This request uses the {mode:?} mode, which the app does not support yet.")] UnknownMode { mode: String }
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PersistMode { Session, Always }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum NativeDeliveryState { Ready, Sending, Unconfirmed }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum DeliveredVerdict { Accept, Decline, Cancel }
}

enum_table! {
    impl PersistMode;
    /// Wire value.
    #[must_use] pub const fn as_str;
    fn from_str;
    { Session => "session", Always => "always" }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct RememberScope { pub tool: String, pub host: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct CommandApproval { pub command: String, pub cwd: Option<String>, pub reason: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct AntigravityPermission { pub action_description: Option<String>, pub always_allow_pattern: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct NativeDelivery { pub state: NativeDeliveryState, pub attempt: String, pub verdict: Option<DeliveredVerdict> }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct PermissionOptions {
        pub allow_all_edits: bool, pub allow_auto_mode: bool, pub permission_directories: Vec<String>,
        pub remember: Option<RememberScope>, pub plan: Option<String>, pub command: Option<CommandApproval>,
        pub exec_policy_amendment: Option<Vec<String>>, pub approval_request_fingerprint: Option<String>,
        pub persist_modes: Vec<PersistMode>, pub antigravity: Option<AntigravityPermission>,
        pub file_changes: Vec<FileChange>, pub suggestions: Vec<PermissionUpdate>,
        pub plan_modes: Vec<PermissionMode>, pub native_delivery: Option<NativeDelivery>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "BrowserHandoffPage"))] pub struct BrowserHandoff { pub remote: bool, pub tab_id: String }
    #[derive(Debug, Clone, PartialEq)] pub struct Decision {
        pub id: String, pub carrying_session_id: String, pub target_session_id: String,
        pub title: String, pub detail: String, pub message: Option<String>, pub tool_input: Option<String>,
        pub browser_handoff: Option<BrowserHandoff>, pub kind: DecisionKind, pub permissions: PermissionOptions,
        pub phase: Option<String>, pub policy_name: Option<String>, pub agent_keeps_working: bool, advertised_feedback: Option<bool>,
    }
}

impl PersistMode {
    methods! { fn parse(value: &Value) -> Option<Self> { value.as_str().and_then(Self::from_str) } }
}

impl RememberScope {
    methods! { #[must_use] pub fn label(&self) -> &str => "The host when present, else the tool." { self.host.as_deref().unwrap_or(&self.tool) } }
}

impl DeliveredVerdict {
    methods! {
        pub(super) const fn matches_action(self, action: &ElicitationAction) -> bool {
            matches!((self, action), (Self::Accept, ElicitationAction::Accept) | (Self::Decline, ElicitationAction::Decline) | (Self::Cancel, ElicitationAction::Cancel))
        }
    }
}

impl NativeDelivery {
    methods! {
        fn parse(value: Option<&Value>) -> Option<Self> {
            let obj = value?.as_object()?;
            let attempt = obj.get("attempt")?.as_str().filter(|a| !a.is_empty())?;
            let state = str_table!(obj.get("state")?.as_str()?; "ready" => NativeDeliveryState::Ready, "sending" => NativeDeliveryState::Sending, "unconfirmed" => NativeDeliveryState::Unconfirmed,)?;
            let verdict = obj.get("action").and_then(Value::as_str).and_then(|s| str_table!(s; "accept" => DeliveredVerdict::Accept, "decline" => DeliveredVerdict::Decline, "cancel" => DeliveredVerdict::Cancel,));
            (state == NativeDeliveryState::Ready || verdict.is_some()).then(|| Self { state, attempt: attempt.to_owned(), verdict })
        }
    }
}

impl PermissionOptions {
    methods! {
        fn from_params(phase: Option<&str>, preview: Option<&str>, extra: &Map<String, Value>) -> Self {
            let text = |key: &str| extra.get(key).and_then(Value::as_str).filter(|v| !v.is_empty()).map(str::to_owned);
            let plan = extra.get("exit_plan_mode").and_then(|p| p.get("plan")).and_then(Value::as_str).filter(|p| !p.is_empty()).map(str::to_owned);
            let remember = extra.get("remember_scope").and_then(|s| {
                Some(RememberScope { tool: s.get("tool").and_then(Value::as_str)?.to_owned(), host: s.get("host").and_then(Value::as_str).map(str::to_owned) })
            });
            let plan_modes = choose! { plan.is_some() => permission_updates::plan_modes(extra.get("plan_modes")); Vec::new() };
            let mut options = build! { Self {
                allow_all_edits: extra.get("allow_all_edits") == Some(&Value::Bool(true)) || plan.is_some(),
                allow_auto_mode: extra.get("allow_auto_mode") == Some(&Value::Bool(true)),
                permission_directories: nonempty_strings(extra.get("permission_directories")).unwrap_or_default(),
                remember, plan,
                command: text("command").map(|command| CommandApproval { command, cwd: text("cwd"), reason: text("reason") }),
                exec_policy_amendment: nonempty_strings(extra.get("execpolicy_amendment")),
                approval_request_fingerprint: text("approval_request_fingerprint"),
                persist_modes: codex_persist_modes(extra.get("_meta")),
                antigravity: (phase == Some(AGY_PERMISSION_PHASE)).then(|| AntigravityPermission { action_description: text("action_description"), always_allow_pattern: text("always_allow_pattern") }),
                file_changes: changes::file_changes(phase, preview, extra),
                suggestions: permission_updates::permission_updates(extra.get("permission_suggestions")),
                plan_modes, native_delivery: NativeDelivery::parse(extra.get("native_delivery")),
            } };
            if options.suggestions.iter().all(|u| options.covers(u)) { options.suggestions.clear(); }
            options
        }
        fn covers(&self, update: &PermissionUpdate) -> bool {
            if update.destination != UpdateDestination::Session { return false; }
            lut! { &update.change;
                UpdateChange::SetMode { mode: PermissionMode::AcceptEdits } => self.allow_all_edits && self.plan.is_none();
                UpdateChange::AddDirectories { directories } => directories.iter().all(|d| self.permission_directories.contains(d));
                _ => false;
            }
        }
        #[must_use] pub fn offers_persist(&self, mode: PersistMode) -> bool => "Whether accepting with `_meta.persist = mode` was offered." {
            self.persist_modes.contains(&mode) || self.antigravity.as_ref().is_some_and(|a| a.always_allow_pattern.is_some())
        }
    }
}

impl BrowserHandoff {
    methods! {
        fn from_request(request: &ElicitationRequest, kind: &DecisionKind) -> Option<Self> {
            if request.params.phase.as_deref() != Some("browser_handoff") || *kind != DecisionKind::Approval { return None; }
            let page = request.params.extra.get("browser_handoff")?;
            let remote = str_table!(page.get("backend")?.as_str()?; "local" => false, "remote" => true,)?;
            let tab_id = page.get("tab_id")?.as_str()?.trim();
            (!tab_id.is_empty()).then(|| Self { remote, tab_id: tab_id.to_owned() })
        }
    }
}

impl Decision {
    methods! {
        #[must_use] pub fn from_request(request: &ElicitationRequest, carrying_session_id: &str) -> Self => "Builds the card for `request`, carried by `carrying_session_id`." {
            let params = &request.params;
            let preview = params.content_preview.as_deref().unwrap_or_default();
            let kind = request_kind(request);
            let permissions = PermissionOptions::from_params(params.phase.as_deref(), params.content_preview.as_deref(), &params.extra);
            let message = params.message.as_deref().map(str::trim).filter(|m| !m.is_empty()).map(str::to_owned);
            let hides_preview = matches!(kind, DecisionKind::Form(_) | DecisionKind::ExternalPage { .. });
            let tool_input = choose! { hides_preview || permissions.plan.is_some() || permissions.command.is_some() => None; changes::format_preview(preview) };
            let detail = detail_text(params.message.as_deref(), preview, hides_preview, &permissions);
            let delivery = permissions.native_delivery.as_ref().map(|d| d.state);
            let browser_handoff = BrowserHandoff::from_request(request, &kind);
            let title = if browser_handoff.is_some() { "Agent needs you in the browser" }
                else if permissions.plan.is_some() { "Review the plan" }
                else if delivery == Some(NativeDeliveryState::Sending) { "Waiting for the agent to confirm" }
                else if delivery == Some(NativeDeliveryState::Unconfirmed) { "Approval delivery unconfirmed" }
                else if matches!(kind, DecisionKind::ExternalPage { .. }) { "Action required" }
                else if matches!(kind, DecisionKind::Choice { .. } | DecisionKind::Form(_)) { "Response requested" }
                else { "Approval requested" };
            build! { Self {
                id: request.elicitation_id.clone(), carrying_session_id: carrying_session_id.to_owned(),
                target_session_id: request.target_session(carrying_session_id).to_owned(),
                title: title.to_owned(), detail, message, tool_input, browser_handoff, kind, permissions,
                phase: params.phase.clone(), policy_name: params.policy_name.clone(),
                agent_keeps_working: params.extra.get("is_blocking") == Some(&Value::Bool(false)),
                advertised_feedback: params.extra.get("accepts_feedback").map(|v| v == &Value::Bool(true)),
            } }
        }
        #[must_use] pub const fn unsupported_reason(&self) -> Option<&UnsupportedReason> => "Why the card cannot be answered natively, if it cannot." {
            lut! { &self.kind; DecisionKind::Unsupported { reason, .. } => Some(reason); _ => None; }
        }
        #[must_use] pub fn external_url(&self) -> Option<&str> => "The safe page to offer as an explicit handoff, if any." {
            lut! { &self.kind; DecisionKind::ExternalPage { url } => Some(url); DecisionKind::Unsupported { external_url, .. } => external_url.as_deref(); _ => None; }
        }
        #[must_use] pub const fn form(&self) -> Option<&DecisionForm> => "The typed form, if the card is one." {
            lut! { &self.kind; DecisionKind::Form(form) => Some(form); _ => None; }
        }
        #[must_use] pub const fn is_plan_review(&self) -> bool => "Whether the card is a plan review." { self.permissions.plan.is_some() }
        #[must_use] pub fn accepts_feedback(&self) -> bool => "Whether a decline can carry feedback the agent receives." {
            if self.kind != DecisionKind::Approval { return false; }
            if let Some(af) = self.advertised_feedback { return af; }
            self.is_plan_review() || (self.phase.as_deref() == Some(PRE_TOOL_USE_PHASE) && self.policy_name.as_deref().is_some_and(|p| FEEDBACK_POLICIES.contains(&p)))
        }
        #[must_use] pub fn remember_label(&self) -> Option<&str> => "The \"don't ask again\" label (host, else tool), if offered." { self.permissions.remember.as_ref().map(RememberScope::label) }
        #[must_use] pub fn targets_other_session(&self) -> bool => "Whether the card was mirrored from another (child) session." { self.target_session_id != self.carrying_session_id }
        #[must_use] pub fn awaits_redelivery(&self) -> bool => "Whether the native terminal never confirmed the verdict sent for this card." {
            self.permissions.native_delivery.as_ref().is_some_and(|d| d.state == NativeDeliveryState::Unconfirmed)
        }
    }
}

methods! {
    fn nonempty_strings(value: Option<&Value>) -> Option<Vec<String>> {
        value?.as_array().filter(|v| !v.is_empty())?.iter().map(|v| v.as_str().filter(|s| !s.is_empty()).map(str::to_owned)).collect()
    }
    fn codex_persist_modes(meta: Option<&Value>) -> Vec<PersistMode> {
        let Some(meta) = meta.and_then(Value::as_object) else { return Vec::new(); };
        if meta.get("codex_approval_kind").and_then(Value::as_str) != Some("mcp_tool_call") { return Vec::new(); }
        let mut modes: Vec<PersistMode> = match meta.get("persist") {
            Some(Value::Array(values)) => values.iter().filter_map(PersistMode::parse).collect(),
            Some(value) => PersistMode::parse(value).into_iter().collect(),
            None => Vec::new(),
        };
        modes.sort();
        modes.dedup();
        modes
    }
    fn single_enum_choice(schema: &Map<String, Value>, properties: &Map<String, Value>) -> Option<DecisionKind> {
        let mut entries = properties.iter();
        let (key, property) = entries.next()?;
        if entries.next().is_some() { return None; }
        let property = property.as_object()?;
        if !property.keys().all(|k| k == "type" || k == "enum") { return None; }
        let options: Vec<String> = property.get("enum")?.as_array()?.iter().map(|v| v.as_str().map(str::to_owned)).collect::<Option<_>>()?;
        if options.is_empty() || DecisionForm::from_schema(schema).is_err() { return None; }
        Some(DecisionKind::Choice { answer_key: key.clone(), options })
    }
    const fn unsupported(reason: UnsupportedReason) -> DecisionKind { DecisionKind::Unsupported { reason, external_url: None } }
    fn schema_kind(schema: Option<&Value>) -> DecisionKind {
        let schema = match schema {
            None | Some(Value::Null) => return DecisionKind::Approval,
            Some(Value::Object(schema)) => schema,
            Some(_) => return unsupported(UnsupportedReason::NonObjectSchema),
        };
        let empty = Map::new();
        let properties = schema.get("properties").and_then(Value::as_object).unwrap_or(&empty);
        if let Some(choice) = single_enum_choice(schema, properties) { return choice; }
        if !properties.is_empty() {
            return lut! { DecisionForm::from_schema(schema); Ok(form) => DecisionKind::Form(form); Err(e) => unsupported(UnsupportedReason::Schema(e)); };
        }
        let only_plain = schema.iter().all(|(k, v)| lut! { k.as_str();
            "type" | "properties" | "title" | "description" | "$schema" | "additionalProperties" => true;
            "required" => v.as_array().is_some_and(Vec::is_empty);
            _ => false;
        });
        let bad_type = schema.get("type").is_some_and(|k| k.as_str() != Some("object"));
        let bad_props = schema.get("properties").is_some_and(|p| !p.is_object());
        choose! { bad_type || bad_props || !only_plain => unsupported(UnsupportedReason::Schema(FormError::NotAnObjectSchema)); DecisionKind::Approval }
    }
    fn question_payload(request: &ElicitationRequest) -> Option<Value> {
        if let Some(p) = request.params.extra.get("ask_user_question").filter(|p| p.get("questions").and_then(Value::as_array).is_some_and(|q| !q.is_empty())) {
            return Some(p.clone());
        }
        preview_questions(request.params.content_preview.as_deref()?)
    }
    fn preview_questions(preview: &str) -> Option<Value> {
        let payload: Value = serde_json::from_str(preview.strip_prefix(ASK_USER_QUESTION_CALL)?.strip_suffix(')')?).ok()?;
        let text = |v: &Value, k: &str| v.get(k).and_then(Value::as_str).filter(|t| !t.is_empty()).map(str::to_owned);
        let questions: Vec<Value> = payload.get("questions")?.as_array()?.iter().filter_map(|q| {
            let options: Vec<Value> = q.get("options")?.as_array()?.iter().filter_map(|o| {
                let mut kept = Map::new();
                kept.insert("label".to_owned(), Value::String(text(o, "label")?));
                for k in ["description", "preview"] { if let Some(v) = text(o, k) { kept.insert(k.to_owned(), Value::String(v)); } }
                Some(Value::Object(kept))
            }).collect();
            if options.is_empty() { return None; }
            let mut kept = Map::new();
            kept.insert("question".to_owned(), Value::String(text(q, "question")?));
            kept.insert("options".to_owned(), Value::Array(options));
            for k in ["header", "id"] { if let Some(v) = text(q, k) { kept.insert(k.to_owned(), Value::String(v)); } }
            for f in ["multiSelect", "isSecret"] { if q.get(f) == Some(&Value::Bool(true)) { kept.insert(f.to_owned(), Value::Bool(true)); } }
            Some(Value::Object(kept))
        }).collect();
        (!questions.is_empty()).then(|| json!({ "questions": questions }))
    }
    fn is_safe_external_url(raw: &str) -> bool {
        Url::parse(raw).is_ok_and(|u| matches!(u.scheme(), "http" | "https") && u.host_str().is_some_and(|h| !h.is_empty()) && u.username().is_empty() && u.password().is_none())
    }
    fn request_kind(request: &ElicitationRequest) -> DecisionKind {
        let params = &request.params;
        let mut kind = question_payload(request).map_or_else(
            || schema_kind(params.requested_schema.as_ref()),
            |payload| lut! { DecisionForm::from_questions(&payload); Ok(form) => DecisionKind::Form(form); Err(e) => unsupported(UnsupportedReason::Question(e)); },
        );
        let url = params.url.as_deref().filter(|u| !u.is_empty());
        if let Some(url) = url.filter(|u| !u.starts_with("/approve/")) {
            kind = choose! { is_safe_external_url(url) => DecisionKind::ExternalPage { url: url.to_owned() }; unsupported(UnsupportedReason::UnsafeConfirmationUrl) };
        }
        lut! { &params.mode;
            ElicitationMode::Unknown { value } => unsupported(UnsupportedReason::UnknownMode { mode: value.clone() });
            ElicitationMode::Url if url.is_none() => unsupported(UnsupportedReason::MissingConfirmationUrl);
            ElicitationMode::Form | ElicitationMode::Url => kind;
        }
    }
    fn detail_text(message: Option<&str>, preview: &str, hides_preview: bool, permissions: &PermissionOptions) -> String {
        let policy = permissions.exec_policy_amendment.as_ref().map(|a| format!("Suggested command policy: {}", a.join(" ")));
        let cmd = permissions.command.as_ref();
        let parts = table! {
            message.map(str::to_owned), cmd.map(|c| c.command.clone()), (!hides_preview).then(|| preview.to_owned()), permissions.plan.clone(), policy,
            cmd.and_then(|c| c.cwd.as_ref()).map(|cwd| format!("Working directory: {cwd}")),
            cmd.and_then(|c| c.reason.as_ref()).map(|r| format!("Reason: {r}")),
            permissions.antigravity.as_ref().and_then(|a| a.action_description.clone()),
        };
        let detail: Vec<String> = parts.into_iter().flatten().filter(|p| !p.is_empty()).collect();
        choose! { detail.is_empty() => "The server is waiting for your response.".to_owned(); detail.join("\n\n") }
    }
}

#[cfg(test)]
mod changes_tests;
#[cfg(test)]
mod claude_tests;
#[cfg(test)]
mod codex_tests;
#[cfg(test)]
mod harness_tests;
#[cfg(test)]
mod omni_tests;
#[cfg(test)]
mod tests;
