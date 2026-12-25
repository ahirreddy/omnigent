//! Projection of persisted items into rows: the single presentation used for history pages and for live commits (`response.output_item.done`, `session.input.consumed`).

use std::borrow::Cow;
use std::collections::BTreeSet;

use omnigent_protocol::content::{self, ContentPart};
use omnigent_protocol::display;
use omnigent_protocol::items::{
    CompactionData, ErrorData, ErrorLevel, FunctionCallData, FunctionCallOutputData, MessageData,
    ReasoningData, ResourceAction, ResourceEventData, RoutingDecisionData, SlashCommandData,
    SlashCommandKind, TerminalCommandData, TerminalCommandKind,
};
use omnigent_protocol::native_tools::{NativeToolItem, NativeToolKind};
use omnigent_protocol::question_reply;
use omnigent_protocol::system_message::{self, SystemMessage, SystemMessageKind};
use omnigent_protocol::{ConversationItem, ItemData, MessageRole};
use serde_json::Value;

use crate::failure_copy::{failure_headline, is_neutral_failure};

use super::markers;
use super::presentation::{SUMMARY_CHARS, TITLE_CHARS, bounded, capitalized, type_title};
use super::reasoning_preview::reasoning_preview;
use super::state::{
    Activity, ActivityKind, Attachment, AttachmentKind, DetailSection, Row, RowRole,
};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, table};

pub_consts! {
    const MESSAGE_DETAIL_CHARS: usize = 16_000;
    const REFERENCE_CHARS: usize = 2_000;
    const SUBAGENT_HANDBACK_TOOL: &str = "SubagentHandback";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum ProjectionError {
        #[error("message `{item_id}` has unknown role `{role}`")] UnknownRole { item_id: String, role: String },
        #[error("session `{session_id}` has unknown status `{status}`")] UnknownStatus { session_id: String, status: String },
    }
}

pub(super) fn handback_calls<'a>(rows: impl Iterator<Item = &'a Row>) -> BTreeSet<String> {
    rows.filter(|row| row.is_handback_report())
        .filter_map(|row| row.call_id.clone())
        .collect()
}

methods! {
    #[must_use] pub fn interrupted_reply(rows: &[Row]) -> Option<usize> => "The reply an interrupt marker refers to: the last message row, when it is the agent's." {
        let at = rows.iter().rposition(|r| matches!(r.role, RowRole::User | RowRole::Assistant))?;
        (rows.get(at)?.role == RowRole::Assistant).then_some(at)
    }
    fn handback_report(call: &FunctionCallData) -> Option<String> {
        if call.name != SUBAGENT_HANDBACK_TOOL { return None; }
        let args = serde_json::from_str::<Value>(&call.arguments).ok()?;
        let report = args.get("message")?.as_str()?;
        (!report.trim().is_empty()).then(|| report.to_owned())
    }
    pub fn drop_handback_results(rows: &mut Vec<Row>) -> bool => "Drops the results of sub-agent handbacks shown as answers." {
        let handbacks = handback_calls(rows.iter());
        if handbacks.is_empty() { return false; }
        let before = rows.len();
        rows.retain(|row| !is_result_of(row, &handbacks));
        rows.len() != before
    }
    pub(super) fn is_result_of(row: &Row, calls: &BTreeSet<String>) -> bool {
        row.activity_kind() == Some(ActivityKind::ToolResult) && row.call_id.as_ref().is_some_and(|c| calls.contains(c))
    }
    pub fn project_item(item: &ConversationItem) -> Result<Option<Row>, ProjectionError> => "The row for one persisted item, or `None` for hidden context.\n# Errors\nA message with an unknown role." {
        let p = Projector { item };
        Ok(Some(match &item.data {
            ItemData::Message(m) => return p.message(m),
            ItemData::FunctionCall(c) => handback_report(c).map_or_else(|| p.function_call(c), |r| p.row(RowRole::Assistant, r)),
            ItemData::FunctionCallOutput(o) => p.function_call_output(o),
            ItemData::Error(e) => p.error(e),
            ItemData::Reasoning(r) => p.reasoning(r),
            ItemData::Compaction(c) => p.compaction(c),
            ItemData::SlashCommand(c) => p.slash_command(c),
            ItemData::TerminalCommand(c) => p.terminal_command(c),
            ItemData::RoutingDecision(r) => p.routing(r),
            ItemData::ResourceEvent(r) => return Ok(p.resource(r)),
            ItemData::NativeTool(n) => p.native_tool(&n.item),
            ItemData::Unknown { item_type, raw } => {
                if raw.get("is_meta") == Some(&Value::Bool(true)) { return Ok(None); }
                p.unknown(item_type, raw)
            }
        }))
    }
    fn sections(values: &[(&str, &str, &str, bool)]) -> Vec<DetailSection> {
        values.iter().filter(|(_, _, text, _)| !text.is_empty())
            .map(|(id, title, text, code)| DetailSection::new(id, title, bounded(text, display::MAX_DISPLAY_CHARS), *code))
            .collect()
    }
}

struct Projector<'a> {
    item: &'a ConversationItem,
}

impl Projector<'_> {
    methods! {
        fn agent(&self) -> Option<String> {
            match &self.item.data {
                ItemData::Message(d) => d.agent.clone(), ItemData::FunctionCall(d) => d.agent.clone(),
                ItemData::Reasoning(d) => d.agent.clone(), ItemData::SlashCommand(d) => d.agent.clone(),
                ItemData::RoutingDecision(d) => d.agent.clone(), _ => None,
            }
        }
        fn row(&self, role: RowRole, text: String) -> Row {
            let mut row = Row::text(self.item.id.clone(), role, text);
            row.call_id = self.item.data.call_id().map(str::to_owned);
            row.response_id.clone_from(&self.item.response_id);
            row.author.clone_from(&self.item.created_by);
            row.agent = self.agent();
            row.created_at = self.item.created_at;
            row
        }
        fn activity(&self, kind: ActivityKind, title: &str, summary: &str, status: Option<&str>, details: Vec<DetailSection>, text: Option<String>) -> Row {
            let (title, summary) = (bounded(title, TITLE_CHARS), bounded(summary, SUMMARY_CHARS));
            let text = text.unwrap_or_else(|| [title.as_str(), summary.as_str()].into_iter().filter(|p| !p.is_empty()).collect::<Vec<_>>().join("\n"));
            let status = status.map(str::to_owned).or_else(|| self.item.status.as_ref().map(|s| s.as_str().to_owned()));
            let mut row = self.row(RowRole::Tool, text);
            row.activity = Some(build! { Activity { kind, title, summary, status, details } });
            row
        }
        const fn is_person_input(&self, m: &MessageData) -> bool { !m.is_meta && (self.item.created_by.is_some() || m.user_authored) }
        fn is_hidden_user_context(&self, m: &MessageData) -> bool { m.is_meta || m.is_interrupt_marker() || (!self.is_person_input(m) && m.is_continuation_summary()) }
        fn message(&self, message: &MessageData) -> Result<Option<Row>, ProjectionError> {
            let role = match &message.role {
                MessageRole::User => RowRole::User,
                MessageRole::Assistant => RowRole::Assistant,
                MessageRole::Unknown { value } => return choose! { message.is_meta => Ok(None); Err(ProjectionError::UnknownRole { item_id: self.item.id.clone(), role: value.clone() }) },
            };
            if role == RowRole::Assistant { return Ok((!message.is_meta).then(|| self.message_row(message, role, None))); }
            if !self.is_person_input(message) {
                if system_message::is_agent_message_content(&message.content) { return Ok(None); }
                if let Some(marker) = system_message::task_notification_marker_content(&message.content) {
                    return Ok(system_message::parse_system_message(&marker).and_then(|n| self.system_notice(&n)));
                }
            }
            if self.is_hidden_user_context(message) { return Ok(None); }
            let joined = content::visible_text(&message.content);
            let text = system_message::strip_automation_context(&joined);
            let origin = system_message::split_session_message_origin(text);
            let body = origin.map_or(text, |o| o.body);
            let replies = question_reply::parse_question_replies(body).unwrap_or_default();
            let body = choose! { replies.is_empty() => Cow::Borrowed(body); Cow::Owned(question_reply::question_reply_text(&replies)) };
            if origin.is_none() && message.attachments().next().is_none() {
                let shown = system_message::without_attached_markers(&body);
                if let Some(notice) = system_message::parse_system_message(&shown) { return Ok(self.system_notice(&notice)); }
            }
            let mut row = self.message_row(message, role, Some(&body));
            row.origin_session_id = origin.map(|o| o.source_id.to_owned());
            row.question_replies = replies;
            Ok(Some(row))
        }
        fn system_notice(&self, notice: &SystemMessage) -> Option<Row> {
            if matches!(notice.kind, SystemMessageKind::SubagentWake | SystemMessageKind::SessionResumed | SystemMessageKind::Interrupted) { return None; }
            let body = bounded(&notice.body, display::MAX_DISPLAY_CHARS);
            Some(self.activity(ActivityKind::SystemNotice, &notice.label, &body, Some(notice.kind.as_str()), sections(&[("body", "Details", &body, false)]), Some(format!("System: {}", notice.label))))
        }
        fn message_row(&self, message: &MessageData, role: RowRole, text: Option<&str>) -> Row {
            let mut row = self.row(role, text.map_or_else(|| content::visible_text(&message.content), str::to_owned));
            row.interrupted = message.interrupted;
            apply_message_parts(&mut row, &message.content, self.item.status.as_ref().map(omnigent_protocol::ItemStatus::as_str));
            row
        }
        fn function_call(&self, call: &FunctionCallData) -> Row {
            let (arguments, name) = (call.safe_arguments(), bounded(&call.name, 160));
            let text = choose! { arguments.is_empty() => format!("Tool call: {}", call.name); format!("Tool call: {}\n{arguments}", call.name) };
            let mut details = sections(&[("arguments", "Arguments", &arguments, true)]);
            if let Some(fields) = super::session_delivery::message(call) { details.push(fields); }
            self.activity(ActivityKind::ToolCall, &name, &arguments, None, details, Some(text))
        }
        fn function_call_output(&self, output: &FunctionCallOutputData) -> Row {
            let text = output.output.safe_text();
            let mut details = sections(&[("output", "Output", &text, true)]);
            if let Some(receipt) = super::session_delivery::receipt(&output.output) { details.push(receipt); }
            self.activity(ActivityKind::ToolResult, "Tool result", &text, None, details, Some(text.clone()))
        }
        fn error(&self, error: &ErrorData) -> Row {
            let message = bounded(&error.message, MESSAGE_DETAIL_CHARS);
            let source = error.source.as_ref().map_or("", |s| s.as_str());
            let is_info = error.level == Some(ErrorLevel::Info);
            let headline = failure_headline(error.title.as_deref(), &error.code, is_info);
            let status = choose! { is_info || is_neutral_failure(&error.code) => "info"; "failed" };
            let details = sections(&table! {
                ("message", "Error", &message, false), ("cause", "Cause", error.cause.as_deref().unwrap_or(""), false),
                ("remediation", "Next step", error.remediation.as_deref().unwrap_or(""), true), ("code", "Code", &error.code, true), ("source", "Source", source, false),
            });
            self.activity(ActivityKind::Error, &headline, &error.message, Some(status), details, Some(format!("Error ({}): {}", error.code, error.message)))
        }
        fn reasoning(&self, reasoning: &ReasoningData) -> Row {
            let summary = reasoning.public_summary();
            let has_text = !summary.trim().is_empty();
            let shown = choose! { has_text => reasoning_preview(&summary); "No public reasoning summary was provided.".to_owned() };
            let full = choose! { has_text => summary.as_str(); &shown };
            let details = sections(&[("summary", "Summary", choose! { has_text => &summary; "" }, false)]);
            self.activity(ActivityKind::Reasoning, "Reasoning summary", &shown, None, details, Some(format!("Reasoning summary\n{}", bounded(full, SUMMARY_CHARS))))
        }
        fn compaction(&self, c: &CompactionData) -> Row {
            let summary = display::safe_display_str(&c.summary);
            let shown = choose! { summary.is_empty() => "Earlier context was summarized for this session."; &summary };
            let tokens = c.token_count.map(|n| n.to_string()).unwrap_or_default();
            let details = sections(&table! {
                ("summary", "Summary", &summary, false), ("model", "Model", c.model.as_deref().unwrap_or_default(), false),
                ("tokens", "Summary tokens", &tokens, false), ("through", "Through item", c.last_item_id.as_deref().unwrap_or_default(), true),
            });
            self.activity(ActivityKind::Compaction, "Conversation compacted", shown, None, details, None)
        }
        fn slash_command(&self, c: &SlashCommandData) -> Row {
            let (name, invocation) = (c.name.trim_matches('/'), c.invocation());
            let output = c.output.as_deref().map(display::safe_display_str).unwrap_or_default();
            let title = choose! { c.kind == SlashCommandKind::Command => format!("Command /{name}"); format!("Skill /{name}") };
            self.activity(ActivityKind::Command, &title, &invocation, None, sections(&[("invocation", "Invocation", &invocation, true), ("output", "Output", &output, true)]), None)
        }
        fn terminal_command(&self, c: &TerminalCommandData) -> Row {
            let safe = |v: &Option<String>| v.as_deref().map(display::safe_display_str).unwrap_or_default();
            let (input, stdout, stderr, is_input) = (safe(&c.input), safe(&c.stdout), safe(&c.stderr), c.kind == TerminalCommandKind::Input);
            let summary = choose! { is_input => input.clone(); [stdout.as_str(), stderr.as_str()].into_iter().filter(|p| !p.is_empty()).collect::<Vec<_>>().join("\n") };
            let title = choose! { is_input => "Terminal command"; "Terminal output" };
            let details = sections(&[("input", "Command", &input, true), ("stdout", "Standard output", &stdout, true), ("stderr", "Standard error", &stderr, true)]);
            self.activity(ActivityKind::Terminal, title, &summary, None, details, None)
        }
        fn routing(&self, r: &RoutingDecisionData) -> Row {
            let title = choose! { r.applied => format!("Using {}", r.model); format!("Would have picked {}", r.model) };
            let rationale = display::safe_display_str(&r.rationale);
            let details = sections(&table! { ("rationale", "Rationale", &rationale, false), ("agent", "Agent", r.agent.as_deref().unwrap_or_default(), false) });
            self.activity(ActivityKind::Routing, &title, &rationale, None, details, None)
        }
        fn resource(&self, r: &ResourceEventData) -> Option<Row> {
            if let Some(m) = markers::marker(r) {
                return Some(self.activity(m.kind, &m.title, &m.summary, Some(m.status.as_str()), m.details, Some(m.text)));
            }
            if r.resource_type == markers::JOURNAL_RESOURCE { return None; }
            let verb = lut! { r.action(); ResourceAction::Created => "created"; ResourceAction::Deleted => "deleted"; ResourceAction::Updated => "updated"; };
            let name = r.resource_name().unwrap_or(r.resource_id.as_str());
            let detail = r.resource.as_ref().map(|f| display::safe_display_text(&Value::Object(f.clone()))).unwrap_or_default();
            let details = sections(&[("event", "Event", &r.event_type, true), ("id", "Resource ID", &r.resource_id, true), ("resource", "Resource", &detail, true)]);
            Some(self.activity(ActivityKind::Resource, &format!("{} {verb}", capitalized(&r.resource_type)), name, None, details, None))
        }
        fn native_tool(&self, native: &NativeToolItem) -> Row {
            let (title, fallback) = match &native.kind {
                NativeToolKind::WebSearchCall => {
                    let opens = native.fields.get("action").and_then(|a| a.get("type")).and_then(Value::as_str) == Some("open_page");
                    (choose! { opens => "Open web page"; "Web search" }.to_owned(), "Provider web activity")
                }
                NativeToolKind::FileSearchCall => ("File search".to_owned(), "Search session files"),
                NativeToolKind::CodeInterpreterCall => ("Code interpreter".to_owned(), "Provider code execution"),
                NativeToolKind::ComputerCall => ("Computer action".to_owned(), "Provider computer activity"),
                NativeToolKind::ImageGenerationCall => ("Image generation".to_owned(), "Generated image output"),
                NativeToolKind::McpCall => (format!("MCP: {}", native.name().unwrap_or("tool")), "Provider tool call"),
                NativeToolKind::McpListTools => ("Available MCP tools".to_owned(), "Provider tool discovery"),
                NativeToolKind::Unknown { value } => (type_title(value), "Provider tool activity"),
            };
            let (summary, detail) = (native.safe_summary().unwrap_or_else(|| fallback.to_owned()), native.safe_detail());
            let mut row = self.activity(ActivityKind::NativeTool, &title, &summary, native.status(), sections(&[("provider", "Provider details", &detail, true)]), None);
            row.call_id = native.call_id().map(str::to_owned);
            if native.has_generated_image() {
                row.attachments = vec![build! { Attachment { id: format!("{}-image", self.item.id), kind: AttachmentKind::Image, title: "Generated image".to_owned(), reference: None, mime_type: None, is_embedded: true } }];
            }
            row
        }
        fn unknown(&self, item_type: &str, raw: &Value) -> Row {
            let details = display::safe_display_text(raw);
            let summary = raw.get("message").or_else(|| raw.get("summary")).map_or_else(|| "Additional session activity".to_owned(), display::safe_display_text);
            self.activity(ActivityKind::Unknown, &type_title(item_type), &summary, None, sections(&[("payload", "Event details", &details, true)]), None)
        }
    }
}

methods! {
    pub(super) fn apply_message_parts(row: &mut Row, parts: &[ContentPart], status: Option<&str>) {
        let (mut attachments, mut details) = (Vec::new(), Vec::new());
        for (index, part) in parts.iter().enumerate() {
            match part {
                ContentPart::Attachment(part) => attachments.push(attachment(&row.id, index, part)),
                ContentPart::Unknown { part_type, detail } if !detail.is_empty() => details.push(DetailSection::new(&format!("content-{index}"), &part_type.replace('_', " "), detail.clone(), true)),
                ContentPart::Text { .. } | ContentPart::Private { .. } | ContentPart::Unknown { .. } => {}
            }
        }
        row.attachments = attachments;
        if !details.is_empty() {
            row.activity = Some(build! { Activity { kind: ActivityKind::Unknown, title: "Message content".to_owned(), summary: bounded(&row.text, SUMMARY_CHARS), status: status.map(str::to_owned), details } });
        }
    }
    fn attachment(row_id: &str, index: usize, part: &content::AttachmentPart) -> Attachment {
        let kind = lut! { part.kind;
            content::AttachmentKind::Image => AttachmentKind::Image; content::AttachmentKind::File => AttachmentKind::File;
            content::AttachmentKind::Audio => AttachmentKind::Audio; content::AttachmentKind::Video => AttachmentKind::Video;
        };
        let title = part.filename.clone().unwrap_or_else(|| format!("{} attachment", capitalized(kind.as_str())));
        let reference = part.reference().filter(|r| !r.is_empty()).map(|r| bounded(r, REFERENCE_CHARS))
            .or_else(|| (part.embedded && part.kind == content::AttachmentKind::Image).then(|| crate::attachments::preview::message_image_reference(row_id, index)).flatten());
        build! { Attachment {
            id: format!("{row_id}-attachment-{index}"), kind, title: bounded(&title, TITLE_CHARS),
            reference, mime_type: part.mime_type.as_deref().map(|m| bounded(m, TITLE_CHARS)), is_embedded: part.embedded,
        } }
    }
}
