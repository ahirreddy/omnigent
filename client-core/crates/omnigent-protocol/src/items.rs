//! Persistent conversation item models (`ItemData` union).

use serde::ser::Error as _;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use serde_json::{Map, Value};

use crate::content::{self, AttachmentPart, ContentPart};
use crate::display;
use crate::error::{DecodeError, FromWire, decode_as, serialized_object};
use crate::native_tools::{NativeToolItem, NativeToolKind};
use crate::wire_enum::{eq_structs, pub_enums, pub_structs, wire_enum};

/// Item types the server's agent loop does not send to the model (`NON_CONTENT_ITEM_TYPES`).
pub const CONTEXT_FREE_ITEM_TYPES: &[&str] = &[
    "compaction",
    "error",
    "resource_event",
    "routing_decision",
    "slash_command",
    "terminal_command",
];

/// Inner provider types that older payloads (and the web client) accept as top-level item types.
pub const BARE_NATIVE_TOOL_TYPES: &[&str] = &[
    "web_search_call",
    "file_search_call",
    "code_interpreter_call",
    "computer_call",
    "image_generation_call",
    "mcp_call",
    "mcp_list_tools",
];

wire_enum! {
    /// `ConversationItem.status`.
    pub enum ItemStatus {
        Completed = "completed" => "`completed`.",
        InProgress = "in_progress" => "`in_progress`.",
        Incomplete = "incomplete" => "`incomplete`.",
        Failed = "failed" => "`failed`.",
    }
    /// `MessageData.role`.
    pub enum MessageRole {
        User = "user" => "`user`.",
        Assistant = "assistant" => "`assistant`.",
    }
    /// Where an error came from (`ErrorData.source`, `response.error`, `response.failed`).
    pub enum ErrorSource {
        Llm = "llm" => "`llm`.",
        Execution = "execution" => "`execution`.",
        Tool = "tool" => "`tool`.",
        Harness = "harness" => "`harness`.",
    }
    /// `ErrorData.level`.
    pub enum ErrorLevel {
        Error = "error" => "`error`: a failure banner.",
        Info = "info" => "`info`: a neutral banner.",
    }
    /// `RoutingDecisionData.scope`.
    pub enum RoutingScope {
        Session = "session" => "`session`.",
        Turn = "turn" => "`turn`.",
        ChildSession = "child_session" => "`child_session`.",
        NativeSubagent = "native_subagent" => "`native_subagent`.",
    }
    /// `SlashCommandData.kind`.
    pub enum SlashCommandKind {
        Skill = "skill" => "`skill` (the server default).",
        Command = "command" => "`command`.",
    }
    /// `TerminalCommandData.kind`.
    pub enum TerminalCommandKind {
        Input = "input" => "`input`: the command text.",
        Output = "output" => "`output`: captured stdout and stderr.",
    }
}

pub_structs! {
    /// One persisted conversation item.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct ConversationItem {
        pub id: String => "Store-assigned item id.",
        pub status: Option<ItemStatus> => "Item status.",
        pub response_id: Option<String> => "The turn or response the item belongs to.",
        pub created_at: Option<i64> => "Unix seconds.",
        pub created_by: Option<String> => "The human author, present only for human-authored items.",
        pub data: ItemData => "The typed payload.",
    }
}

pub_enums! {
    /// The typed payload of an item, by its `type`.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum ItemData {
        Message(MessageData) => "`message`.",
        FunctionCall(FunctionCallData) => "`function_call`.",
        FunctionCallOutput(FunctionCallOutputData) => "`function_call_output`.",
        Error(ErrorData) => "`error`.",
        Reasoning(ReasoningData) => "`reasoning`.",
        Compaction(CompactionData) => "`compaction`.",
        NativeTool(NativeToolData) => "`native_tool` (and the bare provider types in [`BARE_NATIVE_TOOL_TYPES`]).",
        ResourceEvent(ResourceEventData) => "`resource_event`.",
        RoutingDecision(RoutingDecisionData) => "`routing_decision`.",
        SlashCommand(SlashCommandData) => "`slash_command`.",
        TerminalCommand(TerminalCommandData) => "`terminal_command`.",
        Unknown {
            item_type: String => "The item `type`.",
            raw: Value => "The whole item as sent.",
        } => "A type this client does not know.",
    }
    /// A tool result: a string on the current server; older and provider items may send blocks.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    #[serde(untagged)]
    pub enum ToolOutput {
        Text(String) => "A string result (often JSON).",
        Structured(Value) => "Any other JSON result.",
    }
}

impl ToolOutput {
    /// The result, parsed when JSON, sanitised and bounded.
    #[must_use]
    pub fn safe_text(&self) -> String {
        match self {
            Self::Text(text) => display::safe_display_str(text),
            Self::Structured(value) => display::safe_display_text(value),
        }
    }
}

pub_enums! {
    /// One block of a reasoning `summary`.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum ReasoningSummaryPart {
        SummaryText { text: String => "The summary text." } => "`summary_text`: public summary text.",
        Other { part_type: String => "The block type." } => "Any other block.",
    }
    /// A compaction window id: an integer or a string.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    #[serde(untagged)]
    pub enum CompactionWindowId {
        Number(i64) => "Integer id.",
        Text(String) => "String id.",
    }
}

/// `NativeToolData`: a provider tool item wrapped by the server.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct NativeToolData {
    /// The inner provider item.
    pub item: NativeToolItem,
}

pub_enums! {
    /// What a resource receipt records.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
    #[serde(rename_all = "snake_case")]
    pub enum ResourceAction {
        Created => "`*.created`.",
        Deleted => "`*.deleted`.",
        Updated => "Any other event.",
    }
}

const fn default_slash_kind() -> SlashCommandKind {
    SlashCommandKind::Skill
}

eq_structs! {
    /// `MessageData`.
    pub struct MessageData {
        opt input_stable_id: String => "Original submitted id when a native mirror supplies its own item id.",
        req role: MessageRole => "Who wrote the message.",
        /// Content blocks.
        #[serde(deserialize_with = "content::content_parts")]
        content: Vec<ContentPart>,
        /// The agent that wrote an assistant message (wire key `model`).
        #[serde(default, rename = "model", alias = "agent", skip_serializing_if = "Option::is_none")]
        agent: Option<String>,
        flag is_meta => "Durable context that must never be shown as a transcript message.",
        flag user_authored => "Confirmed user input.",
        flag interrupted => "The assistant message was cut off by an interrupt.",
        opt subagent_return_id: String => "Native task id of an explicitly completed child.",
        opt stream_message_id: String => "The native live-preview stream this message finalises.",
        opt phase: String => "Harness phase label, for example Codex `commentary`.",
        opt startup_options: Value => "Startup options of a durable initial input.",
    }
    /// `FunctionCallData`.
    pub struct FunctionCallData {
        /// The calling agent (wire key `model`).
        #[serde(default, rename = "model", alias = "agent", skip_serializing_if = "Option::is_none")]
        agent: Option<String>,
        req name: String => "Tool name.",
        req arguments: String => "Arguments as sent.",
        opt call_id: String => "Call id shared with the output.",
        opt namespace: String => "Tool namespace.",
    }
    /// `FunctionCallOutputData`.
    pub struct FunctionCallOutputData {
        opt call_id: String => "Call id shared with the call.",
        req output: ToolOutput => "The result.",
        opt subagent_return_id: String => "Native task id of an explicitly completed child.",
    }
    /// `ErrorData`: an operator-visible failure.
    pub struct ErrorData {
        opt source: ErrorSource => "Where the error came from.",
        req code: String => "Stable classifier.",
        req message: String => "Human-readable message.",
        opt level: ErrorLevel => "Rendering level.",
        opt title: String => "Short headline.",
        opt cause: String => "Why it failed.",
        opt remediation: String => "A concrete next step.",
    }
    /// `ReasoningData`.
    pub struct ReasoningData {
        /// The reasoning agent (wire key `model`).
        #[serde(default, rename = "model", alias = "agent", skip_serializing_if = "Option::is_none")]
        agent: Option<String>,
        def summary: Vec<ReasoningSummaryPart> => "Summary blocks.",
    }
    /// `CompactionData`.
    pub struct CompactionData {
        req summary: String => "The summary that replaces earlier context.",
        opt last_item_id: String => "The last item (inclusive) the summary covers.",
        opt model: String => "The summarising model.",
        opt token_count: u64 => "Approximate summary token count.",
        opt window_id: CompactionWindowId => "Vendor compaction window id.",
    }
    /// `ResourceEventData`: a durable receipt of a session resource lifecycle event.
    pub struct ResourceEventData {
        req event_type: String => "The SSE event type.",
        req resource_id: String => "The resource id.",
        req resource_type: String => "The resource kind.",
        opt resource: Map<String, Value> => "The full resource for `created`.",
    }
    /// `RoutingDecisionData`.
    pub struct RoutingDecisionData {
        req model: String => "The model the router chose.",
        req applied: bool => "True when the model actually ran.",
        def rationale: String => "The router's explanation.",
        opt agent: String => "The agent the decision applies to.",
        opt harness: String => "The harness the decision applies to.",
        opt scope: RoutingScope => "What the decision governs.",
        opt decision_id: String => "Router decision id.",
        opt raw_model: String => "The router's pick before resolution.",
        opt attempted_override: String => "The model the spawning agent asked for.",
        opt router_source: String => "Which router decided.",
        opt task_description: String => "The task or spawn the decision was for.",
    }
    /// `SlashCommandData`: a receipt of a slash command or skill invocation.
    pub struct SlashCommandData {
        opt input_stable_id: String => "Original submitted id when a native mirror supplies its own item id.",
        /// The harness or agent (wire key `model`).
        #[serde(default, rename = "model", alias = "agent", skip_serializing_if = "Option::is_none")]
        agent: Option<String>,
        /// Skill or command; `skill` when absent.
        #[serde(default = "default_slash_kind")]
        kind: SlashCommandKind,
        req name: String => "Command name, normally without the leading `/`.",
        def arguments: String => "Raw arguments; empty when none.",
        opt output: String => "Command output.",
        opt startup_options: Value => "Startup options of a durable initial input.",
    }
    /// Identity linking a harness shell input to the submitted user message.
    pub struct TerminalSubmission {
        opt stable_id: String => "Client-generated stable send id, when available.",
        opt pending_id: String => "Server-generated queue entry id.",
    }
    /// `TerminalCommandData`: a shell-mode command or its output.
    pub struct TerminalCommandData {
        opt submission: TerminalSubmission => "Present when the harness advertises input correlation.",
        req kind: TerminalCommandKind => "Input or output.",
        opt input: String => "The command text (`input`).",
        opt stdout: String => "Captured stdout (`output`).",
        opt stderr: String => "Captured stderr (`output`).",
    }
}

const CONTINUED_SESSION_PREFIX: &str =
    "This session is being continued from a previous conversation";
const RUNNER_INTERRUPT_HEADER: &str = "[System: interrupted]";
const NATIVE_INTERRUPT_RECORDS: [&str; 2] = [
    "[Request interrupted by user]",
    "[Request interrupted by user for tool use]",
];

impl MessageData {
    /// Text and refusal blocks joined with newlines.
    #[must_use]
    pub fn visible_text(&self) -> String {
        content::visible_text(&self.content)
    }

    /// Attachment descriptors, in order.
    pub fn attachments(&self) -> impl Iterator<Item = &AttachmentPart> {
        self.content.iter().filter_map(|part| match part {
            ContentPart::Attachment(attachment) => Some(attachment),
            _ => None,
        })
    }

    /// True when the message is hidden harness context.
    #[must_use]
    pub fn is_hidden_context(&self) -> bool {
        self.is_meta
            || (self.role == MessageRole::User
                && self
                    .content
                    .iter()
                    .filter_map(ContentPart::text)
                    .any(is_legacy_context))
            || self.is_interrupt_marker()
    }

    /// True for a user message whose text starts with the summary Claude Code injects after `/compact`.
    #[must_use]
    pub fn is_continuation_summary(&self) -> bool {
        self.role == MessageRole::User
            && self
                .content
                .iter()
                .filter_map(ContentPart::text)
                .any(|text| text.starts_with(CONTINUED_SESSION_PREFIX))
    }

    /// True for the user-role record of an interrupt rather than something the person typed.
    #[must_use]
    pub fn is_interrupt_marker(&self) -> bool {
        if self.role != MessageRole::User || self.attachments().next().is_some() {
            return false;
        }
        let text: String = self.content.iter().filter_map(ContentPart::text).collect();
        let first_line = text.split('\n').next().unwrap_or_default();
        first_line == RUNNER_INTERRUPT_HEADER || NATIVE_INTERRUPT_RECORDS.contains(&first_line)
    }
}

fn is_legacy_context(text: &str) -> bool {
    if text.starts_with(CONTINUED_SESSION_PREFIX) {
        return true;
    }
    let text = text.trim();
    text.starts_with("<task-notification>")
        && text.contains("<task-id>")
        && text.contains("</task-notification>")
}

impl FunctionCallData {
    /// The arguments, parsed when JSON, sanitised and bounded.
    #[must_use]
    pub fn safe_arguments(&self) -> String {
        display::safe_display_str(&self.arguments)
    }
}

impl ReasoningData {
    /// The `summary_text` blocks joined with blank lines, bounded; empty when none was given.
    #[must_use]
    pub fn public_summary(&self) -> String {
        let parts: Vec<String> = self
            .summary
            .iter()
            .take(display::MAX_ENTRIES)
            .filter_map(|part| match part {
                ReasoningSummaryPart::SummaryText { text } => {
                    Some(display::bounded(text, display::MAX_STRING_CHARS))
                }
                ReasoningSummaryPart::Other { .. } => None,
            })
            .collect();
        display::bounded(&parts.join("\n\n"), display::MAX_DISPLAY_CHARS)
    }
}

impl ResourceEventData {
    /// Created, deleted or updated, from the event type's suffix.
    #[must_use]
    pub fn action(&self) -> ResourceAction {
        if self.event_type.ends_with(".deleted") {
            ResourceAction::Deleted
        } else if self.event_type.ends_with(".created") {
            ResourceAction::Created
        } else {
            ResourceAction::Updated
        }
    }

    /// The resource's `name`, `path` or `title`, when the receipt carries the resource.
    #[must_use]
    pub fn resource_name(&self) -> Option<&str> {
        let resource = self.resource.as_ref()?;
        ["name", "path", "title"]
            .iter()
            .find_map(|key| resource.get(*key).and_then(Value::as_str))
    }
}

impl SlashCommandData {
    /// `/<name> <arguments>`, with the arguments sanitised.
    #[must_use]
    pub fn invocation(&self) -> String {
        let name = self.name.trim_matches('/');
        let arguments = display::safe_display_str(&self.arguments);
        if arguments.is_empty() {
            format!("/{name}")
        } else {
            format!("/{name} {arguments}")
        }
    }
}

impl ItemData {
    /// The wire `type`.
    #[must_use]
    pub fn wire_type(&self) -> &str {
        match self {
            Self::Message(_) => "message",
            Self::FunctionCall(_) => "function_call",
            Self::FunctionCallOutput(_) => "function_call_output",
            Self::Error(_) => "error",
            Self::Reasoning(_) => "reasoning",
            Self::Compaction(_) => "compaction",
            Self::NativeTool(_) => "native_tool",
            Self::ResourceEvent(_) => "resource_event",
            Self::RoutingDecision(_) => "routing_decision",
            Self::SlashCommand(_) => "slash_command",
            Self::TerminalCommand(_) => "terminal_command",
            Self::Unknown { item_type, .. } => item_type,
        }
    }

    /// True for types the server keeps out of model context (see [`CONTEXT_FREE_ITEM_TYPES`]).
    #[must_use]
    pub fn is_context_free(&self) -> bool {
        CONTEXT_FREE_ITEM_TYPES.contains(&self.wire_type())
    }

    /// The call id of a function call, its output, or a provider tool call.
    #[must_use]
    pub fn call_id(&self) -> Option<&str> {
        match self {
            Self::FunctionCall(data) => data.call_id.as_deref(),
            Self::FunctionCallOutput(data) => data.call_id.as_deref(),
            Self::NativeTool(data) => data.item.call_id(),
            _ => None,
        }
    }

    fn decode(item_type: &str, payload: Map<String, Value>) -> Result<Self, DecodeError> {
        let context = || format!("item `{item_type}`");
        let val = Value::Object(payload);
        Ok(match item_type {
            "message" => Self::Message(decode_as(val, context)?),
            "function_call" => Self::FunctionCall(decode_as(val, context)?),
            "function_call_output" => Self::FunctionCallOutput(decode_as(val, context)?),
            "error" => Self::Error(validated_error(decode_as(val, context)?)?),
            "reasoning" => Self::Reasoning(decode_as(val, context)?),
            "compaction" => Self::Compaction(decode_as(val, context)?),
            "native_tool" => Self::NativeTool(native_tool_wrapper(val)?),
            "resource_event" => Self::ResourceEvent(decode_as(val, context)?),
            "routing_decision" => Self::RoutingDecision(decode_as(val, context)?),
            "slash_command" => Self::SlashCommand(decode_as(val, context)?),
            "terminal_command" => Self::TerminalCommand(decode_as(val, context)?),
            bare => {
                let Value::Object(mut fields) = val else {
                    return Err(DecodeError::NotAnObject { context: context() });
                };
                fields
                    .entry("type")
                    .or_insert_with(|| Value::String(bare.to_owned()));
                Self::NativeTool(NativeToolData {
                    item: NativeToolItem::from_fields(fields)?,
                })
            }
        })
    }
}

fn is_known_item_type(item_type: &str) -> bool {
    matches!(
        item_type,
        "message"
            | "function_call"
            | "function_call_output"
            | "error"
            | "reasoning"
            | "compaction"
            | "native_tool"
            | "resource_event"
            | "routing_decision"
            | "slash_command"
            | "terminal_command"
    ) || BARE_NATIVE_TOOL_TYPES.contains(&item_type)
}

fn validated_error(data: ErrorData) -> Result<ErrorData, DecodeError> {
    for (field, value) in [("code", &data.code), ("message", &data.message)] {
        if value.trim().is_empty() {
            return Err(DecodeError::missing("item `error`", field));
        }
    }
    Ok(data)
}

fn native_tool_wrapper(value: Value) -> Result<NativeToolData, DecodeError> {
    match value {
        Value::Object(mut fields) => match fields.remove("item") {
            Some(Value::Object(item)) => Ok(NativeToolData {
                item: NativeToolItem::from_fields(item)?,
            }),
            _ => Err(DecodeError::missing("item `native_tool`", "item")),
        },
        _ => Err(DecodeError::NotAnObject {
            context: "item `native_tool`".to_owned(),
        }),
    }
}

impl ConversationItem {
    /// The item's wire type.
    #[must_use]
    pub fn item_type(&self) -> &str {
        self.data.wire_type()
    }

    /// True for a message that is hidden harness context (see [`MessageData::is_hidden_context`]).
    #[must_use]
    pub fn is_hidden_context(&self) -> bool {
        matches!(&self.data, ItemData::Message(message) if message.is_hidden_context())
    }

    /// True for an interrupt marker message (see [`MessageData::is_interrupt_marker`]).
    #[must_use]
    pub fn is_interrupt_marker(&self) -> bool {
        matches!(&self.data, ItemData::Message(message) if message.is_interrupt_marker())
    }

    /// The native tool kind, for a provider tool item.
    #[must_use]
    pub const fn native_tool_kind(&self) -> Option<&NativeToolKind> {
        match &self.data {
            ItemData::NativeTool(data) => Some(&data.item.kind),
            _ => None,
        }
    }

    /// Builds an item from the nested `{item_id, type, data}` triple of `session.input.consumed`.
    /// # Errors
    /// As [`FromWire::from_value`].
    pub fn from_parts(
        id: &str,
        item_type: &str,
        data: Map<String, Value>,
        created_by: Option<&str>,
    ) -> Result<Self, DecodeError> {
        let mut fields = Map::new();
        fields.insert("id".to_owned(), Value::String(id.to_owned()));
        fields.insert("type".to_owned(), Value::String(item_type.to_owned()));
        fields.insert("data".to_owned(), Value::Object(data));
        if let Some(created_by) = created_by {
            fields.insert(
                "created_by".to_owned(),
                Value::String(created_by.to_owned()),
            );
        }
        Self::from_value(Value::Object(fields))
    }
}

pub(crate) fn required_string(
    fields: &Map<String, Value>,
    key: &str,
    context: &str,
) -> Result<String, DecodeError> {
    match fields.get(key) {
        Some(Value::String(value)) if !value.is_empty() => Ok(value.clone()),
        _ => Err(DecodeError::missing(context, key)),
    }
}

fn optional<T: serde::de::DeserializeOwned>(
    fields: &Map<String, Value>,
    key: &str,
    context: &str,
) -> Result<Option<T>, DecodeError> {
    match fields.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(value) => serde_json::from_value(value.clone())
            .map(Some)
            .map_err(|error| DecodeError::Invalid {
                context: format!("{context} `{key}`"),
                message: error.to_string(),
            }),
    }
}

impl FromWire for ConversationItem {
    fn from_value(value: Value) -> Result<Self, DecodeError> {
        let Value::Object(mut fields) = value else {
            return Err(DecodeError::NotAnObject {
                context: "item".to_owned(),
            });
        };
        let id = required_string(&fields, "id", "item")?;
        let item_type = required_string(&fields, "type", "item")?;
        let context = format!("item `{item_type}`");
        let status = optional(&fields, "status", &context)?;
        let response_id = optional(&fields, "response_id", &context)?;
        let created_at = optional(&fields, "created_at", &context)?;
        let created_by = optional(&fields, "created_by", &context)?;
        let data = if is_known_item_type(&item_type) {
            let payload = match fields.remove("data") {
                Some(Value::Object(nested)) => nested,
                Some(other) => {
                    fields.insert("data".to_owned(), other);
                    fields
                }
                None => fields,
            };
            ItemData::decode(&item_type, payload)?
        } else {
            ItemData::Unknown {
                item_type,
                raw: Value::Object(fields),
            }
        };
        Ok(Self {
            id,
            status,
            response_id,
            created_at,
            created_by,
            data,
        })
    }
}

impl<'de> Deserialize<'de> for ConversationItem {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        Self::from_value(Value::deserialize(deserializer)?).map_err(serde::de::Error::custom)
    }
}

impl Serialize for ConversationItem {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let data = match &self.data {
            ItemData::Unknown { raw, .. } => return raw.serialize(serializer),
            ItemData::Message(data) => serde_json::to_value(data),
            ItemData::FunctionCall(data) => serde_json::to_value(data),
            ItemData::FunctionCallOutput(data) => serde_json::to_value(data),
            ItemData::Error(data) => serde_json::to_value(data),
            ItemData::Reasoning(data) => serde_json::to_value(data),
            ItemData::Compaction(data) => serde_json::to_value(data),
            ItemData::NativeTool(data) => serde_json::to_value(data),
            ItemData::ResourceEvent(data) => serde_json::to_value(data),
            ItemData::RoutingDecision(data) => serde_json::to_value(data),
            ItemData::SlashCommand(data) => serde_json::to_value(data),
            ItemData::TerminalCommand(data) => serde_json::to_value(data),
        }
        .map_err(S::Error::custom)?;
        let data = serialized_object(data, "item data")?;
        let mut fields = Map::new();
        fields.insert("id".to_owned(), Value::String(self.id.clone()));
        fields.insert(
            "type".to_owned(),
            Value::String(self.item_type().to_owned()),
        );
        for (key, value) in [
            (
                "status",
                self.status.as_ref().map(|s| s.as_str().to_owned()),
            ),
            ("response_id", self.response_id.clone()),
            ("created_by", self.created_by.clone()),
        ] {
            if let Some(value) = value {
                fields.insert(key.to_owned(), Value::String(value));
            }
        }
        if let Some(created_at) = self.created_at {
            fields.insert("created_at".to_owned(), Value::from(created_at));
        }
        fields.extend(data);
        fields.serialize(serializer)
    }
}

impl Serialize for ReasoningSummaryPart {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let mut fields = Map::new();
        match self {
            Self::SummaryText { text } => {
                fields.insert("type".to_owned(), Value::String("summary_text".to_owned()));
                fields.insert("text".to_owned(), Value::String(text.clone()));
            }
            Self::Other { part_type } => {
                fields.insert("type".to_owned(), Value::String(part_type.clone()));
            }
        }
        fields.serialize(serializer)
    }
}

impl<'de> Deserialize<'de> for ReasoningSummaryPart {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        use serde::de::Error;
        let Value::Object(fields) = Value::deserialize(deserializer)? else {
            return Err(D::Error::custom("reasoning summary block is not an object"));
        };
        let Some(Value::String(part_type)) = fields.get("type") else {
            return Err(D::Error::custom("reasoning summary block has no type"));
        };
        if part_type != "summary_text" {
            return Ok(Self::Other {
                part_type: part_type.clone(),
            });
        }
        match fields.get("text") {
            Some(Value::String(text)) => Ok(Self::SummaryText { text: text.clone() }),
            _ => Err(D::Error::custom("summary_text block has no text")),
        }
    }
}

#[cfg(test)]
#[path = "items_tests.rs"]
mod tests;
