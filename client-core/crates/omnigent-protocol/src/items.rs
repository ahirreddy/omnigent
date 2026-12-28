//! Persistent conversation item models (`ItemData` union).
use crate::content::{self, AttachmentPart, ContentPart};
use crate::display;
use crate::error::{DecodeError, FromWire, decode_as};
use crate::native_tools::NativeToolItem;
use crate::wire_enum::{de_from_wire, eq_structs, impl_fns, pub_structs, table, wire_enum};
use serde::ser::{Error as _, Impossible, SerializeMap, SerializeStruct};
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use serde_json::{Map, Value};
pub const BARE_NATIVE_TOOL_TYPES: &[&str] = &table!(
    "web_search_call",
    "file_search_call",
    "code_interpreter_call",
    "computer_call",
    "image_generation_call",
    "mcp_call",
    "mcp_list_tools"
);
wire_enum! {
    pub enum ItemStatus { Completed = "completed", InProgress = "in_progress", Incomplete = "incomplete", Failed = "failed" }
    pub enum MessageRole { User = "user", Assistant = "assistant" }
    pub enum ErrorSource { Llm = "llm", Execution = "execution", Tool = "tool", Harness = "harness" }
    pub enum ErrorLevel { Error = "error", Info = "info" }
    pub enum RoutingScope { Session = "session", Turn = "turn", ChildSession = "child_session", NativeSubagent = "native_subagent" }
    pub enum SlashCommandKind { Skill = "skill", Command = "command" }
    pub enum TerminalCommandKind { Input = "input", Output = "output" }
}
pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct ConversationItem {
        id: String, status: Option<ItemStatus>, response_id: Option<String>,
        created_at: Option<i64>, created_by: Option<String>, data: ItemData,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Serialize)]
    pub struct NativeToolData { item: NativeToolItem }
}
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum ToolOutput {
    Text(String),
    Structured(Value),
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReasoningSummaryPart {
    SummaryText { text: String },
    Other { part_type: String },
}
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum CompactionWindowId {
    Number(i64),
    Text(String),
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ResourceAction {
    Created,
    Deleted,
    Updated,
}
const fn default_slash_kind() -> SlashCommandKind {
    SlashCommandKind::Skill
}
eq_structs! {
    pub struct MessageData {
        opt input_stable_id: String, req role: MessageRole,
        #[serde(deserialize_with = "content::content_parts")] content: Vec<ContentPart>,
        #[serde(default, rename = "model", alias = "agent", skip_serializing_if = "Option::is_none")] agent: Option<String>,
        flag { is_meta, user_authored, interrupted },
        opt { subagent_return_id: String, stream_message_id: String, phase: String, startup_options: Value },
    }
    pub struct FunctionCallData {
        #[serde(default, rename = "model", alias = "agent", skip_serializing_if = "Option::is_none")] agent: Option<String>,
        req { name: String, arguments: String }, opt { call_id: String, namespace: String },
    }
    pub struct FunctionCallOutputData { opt call_id: String, req output: ToolOutput, opt subagent_return_id: String }
    pub struct ErrorData {
        opt source: ErrorSource, req { code: String, message: String },
        opt { level: ErrorLevel, title: String, cause: String, remediation: String },
    }
    pub struct ReasoningData {
        #[serde(default, rename = "model", alias = "agent", skip_serializing_if = "Option::is_none")] agent: Option<String>,
        def summary: Vec<ReasoningSummaryPart>,
    }
    pub struct CompactionData {
        req summary: String,
        opt { last_item_id: String, model: String, token_count: u64, window_id: CompactionWindowId },
    }
    pub struct ResourceEventData {
        req { event_type: String, resource_id: String, resource_type: String },
        opt resource: Map<String, Value>,
    }
    pub struct RoutingDecisionData {
        req { model: String, applied: bool }, def rationale: String,
        opt {
            agent: String, harness: String, scope: RoutingScope, decision_id: String,
            raw_model: String, attempted_override: String, router_source: String, task_description: String,
        },
    }
    pub struct SlashCommandData {
        opt input_stable_id: String,
        #[serde(default, rename = "model", alias = "agent", skip_serializing_if = "Option::is_none")] agent: Option<String>,
        #[serde(default = "default_slash_kind")] kind: SlashCommandKind,
        req name: String, def arguments: String, opt { output: String, startup_options: Value },
    }
    pub struct TerminalSubmission { opt { stable_id: String, pending_id: String } }
    pub struct TerminalCommandData {
        opt submission: TerminalSubmission, req kind: TerminalCommandKind,
        opt { input: String, stdout: String, stderr: String },
    }
}
macro_rules! item_variants {
    ($( $v:ident($ty:ty) = $wire:literal $(=> $dec:expr)? ),+ $(,)?) => {
        #[derive(Debug, Clone, PartialEq, Eq)]
        pub enum ItemData { $( $v($ty), )+ Unknown { item_type: String, raw: Value } }
        impl ItemData {
            #[must_use]
            pub fn wire_type(&self) -> &str {
                match self { $( Self::$v(_) => $wire, )+ Self::Unknown { item_type, .. } => item_type }
            }
            fn decode(item_type: &str, payload: Map<String, Value>) -> Result<Self, DecodeError> {
                let (context, val) = (|| format!("item `{item_type}`"), Value::Object(payload));
                Ok(match item_type {
                    $( $wire => Self::$v(item_variants!(@dec val, context $(, $dec)?)), )+
                    bare => {
                        let Value::Object(mut fields) = val else { return Err(DecodeError::NotAnObject { context: context() }); };
                        fields.entry("type").or_insert_with(|| Value::String(bare.to_owned()));
                        Self::NativeTool(NativeToolData { item: NativeToolItem::from_fields(fields)? })
                    }
                })
            }
            fn serialize_fields<M: SerializeMap>(&self, map: &mut M) -> Result<(), M::Error> {
                match self {
                    $( Self::$v(data) => data.serialize(FlatMapSerializer(map)), )+
                    Self::Unknown { raw, .. } => raw.serialize(FlatMapSerializer(map)),
                }
            }
        }
        fn is_known_item_type(item_type: &str) -> bool {
            matches!(item_type, $( $wire )|+) || BARE_NATIVE_TOOL_TYPES.contains(&item_type)
        }
    };
    (@dec $val:ident, $ctx:ident) => { decode_as($val, $ctx)? };
    (@dec $val:ident, $ctx:ident, $dec:expr) => { ($dec)($val, $ctx)? };
}
item_variants! {
    Message(MessageData) = "message", FunctionCall(FunctionCallData) = "function_call",
    FunctionCallOutput(FunctionCallOutputData) = "function_call_output",
    Error(ErrorData) = "error" => |v, c| validated_error(decode_as(v, c)?),
    Reasoning(ReasoningData) = "reasoning", Compaction(CompactionData) = "compaction",
    NativeTool(NativeToolData) = "native_tool" => |v, _| native_tool_wrapper(v),
    ResourceEvent(ResourceEventData) = "resource_event", RoutingDecision(RoutingDecisionData) = "routing_decision",
    SlashCommand(SlashCommandData) = "slash_command", TerminalCommand(TerminalCommandData) = "terminal_command",
}
const CONTINUED_SESSION_PREFIX: &str =
    "This session is being continued from a previous conversation";
const RUNNER_INTERRUPT_HEADER: &str = "[System: interrupted]";
const NATIVE_INTERRUPT_RECORDS: [&str; 2] = [
    "[Request interrupted by user]",
    "[Request interrupted by user for tool use]",
];
impl_fns! {
    ToolOutput {
        #[must_use] pub fn safe_text(&self) -> String => match self {
            Self::Text(text) => display::safe_display_str(text),
            Self::Structured(value) => display::safe_display_text(value),
        };
    }
    MessageData {
        #[must_use] pub fn visible_text(&self) -> String => content::visible_text(&self.content);
        pub fn attachments(&self) -> impl Iterator<Item = &AttachmentPart> => self.content.iter().filter_map(|p| match p { ContentPart::Attachment(a) => Some(a), _ => None });
        fn texts(&self) -> impl Iterator<Item = &str> => self.content.iter().filter_map(ContentPart::text);
        #[must_use] pub fn is_hidden_context(&self) -> bool => self.is_meta || (self.role == MessageRole::User && self.texts().any(is_legacy_context)) || self.is_interrupt_marker();
        #[must_use] pub fn is_continuation_summary(&self) -> bool => self.role == MessageRole::User && self.texts().any(|t| t.starts_with(CONTINUED_SESSION_PREFIX));
        #[must_use] pub fn is_interrupt_marker(&self) -> bool => {
            if self.role != MessageRole::User || self.attachments().next().is_some() { return false; }
            let text: String = self.texts().collect();
            let first = text.split('\n').next().unwrap_or_default();
            first == RUNNER_INTERRUPT_HEADER || NATIVE_INTERRUPT_RECORDS.contains(&first)
        };
    }
    FunctionCallData { #[must_use] pub fn safe_arguments(&self) -> String => display::safe_display_str(&self.arguments); }
    ReasoningData {
        #[must_use] pub fn public_summary(&self) -> String => {
            let parts: Vec<String> = self.summary.iter().take(display::MAX_ENTRIES).filter_map(|p| match p {
                ReasoningSummaryPart::SummaryText { text } => Some(display::bounded(text, display::MAX_STRING_CHARS)),
                ReasoningSummaryPart::Other { .. } => None,
            }).collect();
            display::bounded(&parts.join("\n\n"), display::MAX_DISPLAY_CHARS)
        };
    }
    ResourceEventData {
        #[must_use] pub fn action(&self) -> ResourceAction => if self.event_type.ends_with(".deleted") {
            ResourceAction::Deleted
        } else if self.event_type.ends_with(".created") {
            ResourceAction::Created
        } else {
            ResourceAction::Updated
        };
        #[must_use] pub fn resource_name(&self) -> Option<&str> => {
            let r = self.resource.as_ref()?;
            ["name", "path", "title"].iter().find_map(|k| r.get(*k).and_then(Value::as_str))
        };
    }
    SlashCommandData {
        #[must_use] pub fn invocation(&self) -> String => {
            let (name, args) = (self.name.trim_matches('/'), display::safe_display_str(&self.arguments));
            if args.is_empty() { format!("/{name}") } else { format!("/{name} {args}") }
        };
    }
    ItemData {
        #[must_use] pub fn call_id(&self) -> Option<&str> => match self {
            Self::FunctionCall(d) => d.call_id.as_deref(),
            Self::FunctionCallOutput(d) => d.call_id.as_deref(),
            Self::NativeTool(d) => d.item.call_id(),
            _ => None,
        };
    }
    ConversationItem {
        #[must_use] pub fn item_type(&self) -> &str => self.data.wire_type();
        #[must_use] pub fn is_hidden_context(&self) -> bool => matches!(&self.data, ItemData::Message(m) if m.is_hidden_context());
        #[must_use] pub fn is_interrupt_marker(&self) -> bool => matches!(&self.data, ItemData::Message(m) if m.is_interrupt_marker());
        pub fn from_parts(id: &str, item_type: &str, data: Map<String, Value>, created_by: Option<&str>) -> Result<Self, DecodeError> => {
            let mut fields = Map::from_iter([
                ("id".to_owned(), Value::String(id.to_owned())),
                ("type".to_owned(), Value::String(item_type.to_owned())),
                ("data".to_owned(), Value::Object(data)),
            ]);
            if let Some(created_by) = created_by { fields.insert("created_by".to_owned(), Value::String(created_by.to_owned())); }
            Self::from_value(Value::Object(fields))
        };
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
pub(crate) fn required_string(
    fields: &Map<String, Value>,
    key: &str,
    context: &str,
) -> Result<String, DecodeError> {
    match fields.get(key) {
        Some(Value::String(v)) if !v.is_empty() => Ok(v.clone()),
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
        Some(v) => serde_json::from_value(v.clone())
            .map(Some)
            .map_err(|e| DecodeError::Invalid {
                context: format!("{context} `{key}`"),
                message: e.to_string(),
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
        let (id, item_type) = (
            required_string(&fields, "id", "item")?,
            required_string(&fields, "type", "item")?,
        );
        let ctx = format!("item `{item_type}`");
        let (status, response_id, created_at, created_by) = (
            optional(&fields, "status", &ctx)?,
            optional(&fields, "response_id", &ctx)?,
            optional(&fields, "created_at", &ctx)?,
            optional(&fields, "created_by", &ctx)?,
        );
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
de_from_wire!(ConversationItem);
struct FlatMapSerializer<'a, M>(&'a mut M);
impl<M: SerializeMap> SerializeStruct for FlatMapSerializer<'_, M> {
    type Ok = ();
    type Error = M::Error;
    fn serialize_field<T: Serialize + ?Sized>(
        &mut self,
        key: &'static str,
        value: &T,
    ) -> Result<(), M::Error> {
        self.0.serialize_entry(key, value)
    }
    fn end(self) -> Result<(), M::Error> {
        Ok(())
    }
}
impl<M: SerializeMap> SerializeMap for FlatMapSerializer<'_, M> {
    type Ok = ();
    type Error = M::Error;
    fn serialize_key<T: Serialize + ?Sized>(&mut self, key: &T) -> Result<(), M::Error> {
        self.0.serialize_key(key)
    }
    fn serialize_value<T: Serialize + ?Sized>(&mut self, value: &T) -> Result<(), M::Error> {
        self.0.serialize_value(value)
    }
    fn serialize_entry<K: Serialize + ?Sized, V: Serialize + ?Sized>(
        &mut self,
        key: &K,
        value: &V,
    ) -> Result<(), M::Error> {
        self.0.serialize_entry(key, value)
    }
    fn end(self) -> Result<(), M::Error> {
        Ok(())
    }
}
impl<M: SerializeMap> Serializer for FlatMapSerializer<'_, M> {
    type Ok = ();
    type Error = M::Error;
    type SerializeSeq = Impossible<(), M::Error>;
    type SerializeTuple = Impossible<(), M::Error>;
    type SerializeTupleStruct = Impossible<(), M::Error>;
    type SerializeTupleVariant = Impossible<(), M::Error>;
    type SerializeMap = Self;
    type SerializeStruct = Self;
    type SerializeStructVariant = Impossible<(), M::Error>;
    fn serialize_bool(self, _: bool) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_i8(self, _: i8) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_i16(self, _: i16) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_i32(self, _: i32) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_i64(self, _: i64) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_u8(self, _: u8) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_u16(self, _: u16) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_u32(self, _: u32) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_u64(self, _: u64) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_f32(self, _: f32) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_f64(self, _: f64) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_char(self, _: char) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_str(self, _: &str) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_bytes(self, _: &[u8]) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_none(self) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_some<T: Serialize + ?Sized>(self, _: &T) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_unit(self) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_unit_struct(self, _: &'static str) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_unit_variant(self, _: &'static str, _: u32, _: &'static str) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_newtype_struct<T: Serialize + ?Sized>(self, _: &'static str, v: &T) -> Result<(), M::Error> { v.serialize(self) }
    fn serialize_newtype_variant<T: Serialize + ?Sized>(self, _: &'static str, _: u32, _: &'static str, _: &T) -> Result<(), M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_seq(self, _: Option<usize>) -> Result<Self::SerializeSeq, M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_tuple(self, _: usize) -> Result<Self::SerializeTuple, M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_tuple_struct(self, _: &'static str, _: usize) -> Result<Self::SerializeTupleStruct, M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_tuple_variant(self, _: &'static str, _: u32, _: &'static str, _: usize) -> Result<Self::SerializeTupleVariant, M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
    fn serialize_map(self, _: Option<usize>) -> Result<Self::SerializeMap, M::Error> { Ok(self) }
    fn serialize_struct(self, _: &'static str, _: usize) -> Result<Self::SerializeStruct, M::Error> { Ok(self) }
    fn serialize_struct_variant(self, _: &'static str, _: u32, _: &'static str, _: usize) -> Result<Self::SerializeStructVariant, M::Error> { Err(M::Error::custom("item data must serialize to an object")) }
}
impl Serialize for ConversationItem {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        if let ItemData::Unknown { raw, .. } = &self.data {
            return raw.serialize(serializer);
        }
        let mut map = serializer.serialize_map(None)?;
        map.serialize_entry("id", &self.id)?;
        map.serialize_entry("type", self.item_type())?;
        if let Some(status) = &self.status {
            map.serialize_entry("status", status.as_str())?;
        }
        if let Some(response_id) = &self.response_id {
            map.serialize_entry("response_id", response_id)?;
        }
        if let Some(created_by) = &self.created_by {
            map.serialize_entry("created_by", created_by)?;
        }
        if let Some(created_at) = self.created_at {
            map.serialize_entry("created_at", &created_at)?;
        }
        self.data.serialize_fields(&mut map)?;
        map.end()
    }
}
impl Serialize for ReasoningSummaryPart {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        match self {
            Self::SummaryText { text } => {
                let mut map = serializer.serialize_map(Some(2))?;
                map.serialize_entry("type", "summary_text")?;
                map.serialize_entry("text", text)?;
                map.end()
            }
            Self::Other { part_type } => {
                let mut map = serializer.serialize_map(Some(1))?;
                map.serialize_entry("type", part_type)?;
                map.end()
            }
        }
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
