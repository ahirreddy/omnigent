//! Presentation helpers: bounded display text, session sections and configuration labels.
//!
//! Ported from `NativeLab`'s `SessionEventState.sections`, `String.boundedDisplay`,
//! `SessionConfiguration.modelLabel`/`effortLabel` and the reducer's stable fingerprints.

use omnigent_protocol::display;
use omnigent_protocol::sessions::{McpStartupStatus, ModelUsage};
use serde_json::{Map, Value};

use super::state::{
    ChangedFiles, DetailSection, ReportedValue, Row, SessionEventState, SessionSettings,
};
use crate::sandbox_state::LaunchStage;

/// Default bound of an activity summary.
pub(super) const SUMMARY_CHARS: usize = 320;
/// Bound of an activity title.
pub(super) const TITLE_CHARS: usize = 200;
/// Bound of one session-section detail.
pub(super) const SECTION_DETAIL_CHARS: usize = 16_384;
/// Rows shown at most per session-section list.
pub(super) const SECTION_ENTRIES: usize = 500;

/// One block of the session activity surface (status, usage, plan, resources, children...).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct EventSection {
    /// Stable id, for example `usage` or `child-<id>`.
    pub id: String,
    /// Heading.
    pub title: String,
    /// One line.
    pub summary: String,
    /// Detail blocks.
    pub details: Vec<DetailSection>,
    /// A session the section links to (a child, or the superseding session).
    pub session_id: Option<String>,
}

impl EventSection {
    pub(super) fn new(id: &str, title: &str, summary: impl Into<String>) -> Self {
        Self {
            id: id.to_owned(),
            title: title.to_owned(),
            summary: summary.into(),
            details: Vec::new(),
            session_id: None,
        }
    }

    fn with_details(mut self, details: Vec<DetailSection>) -> Self {
        self.details = details;
        self
    }
}

/// Cuts `text` to `limit` characters with a truncation marker.
#[must_use]
pub(super) fn bounded(text: &str, limit: usize) -> String {
    display::bounded(text, limit)
}

/// The first `limit` characters of `text`, without a marker.
#[must_use]
pub(super) fn prefix_chars(text: &str, limit: usize) -> String {
    text.chars().take(limit).collect()
}

/// Foundation's `String.capitalized`: the first letter of each word upper-cased, the rest lower.
#[must_use]
pub fn capitalized(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut at_word_start = true;
    for character in text.chars() {
        if at_word_start {
            out.extend(character.to_uppercase());
        } else {
            out.extend(character.to_lowercase());
        }
        at_word_start = character.is_whitespace();
    }
    out
}

/// A type name for display: underscores become spaces, words are capitalised.
#[must_use]
pub(super) fn type_title(item_type: &str) -> String {
    capitalized(&item_type.replace('_', " "))
}

/// 64-bit FNV-1a of the UTF-8 bytes: stable ids for event rows.
#[must_use]
pub fn fingerprint(text: &str) -> u64 {
    text.bytes()
        .fold(14_695_981_039_346_656_037_u64, |hash, byte| {
            (hash ^ u64::from(byte)).wrapping_mul(1_099_511_628_211)
        })
}

/// Formats a number the way Swift's `"\(double)"` does for the values the stream sends.
#[must_use]
pub(super) fn swift_number(value: f64) -> String {
    if value.is_finite() && value.fract() == 0.0 {
        format!("{value:.1}")
    } else {
        format!("{value}")
    }
}

/// Everything a row shows, joined: text, activity title and summary, and detail texts.
#[must_use]
pub fn display_text(row: &Row) -> String {
    let mut parts = vec![row.text.clone()];
    if let Some(activity) = &row.activity {
        parts.push(activity.title.clone());
        parts.push(activity.summary.clone());
        parts.extend(activity.details.iter().map(|detail| detail.text.clone()));
    } else {
        parts.push(String::new());
        parts.push(String::new());
    }
    parts.join("\n")
}

/// The model label of a configuration: smart routing, a known option title, the raw value, or
/// whether the harness default applies.
#[must_use]
pub fn model_label(settings: &SessionSettings) -> String {
    if settings.routing_mode.as_deref() == Some("on") {
        return "Smart routing".to_owned();
    }
    let from_terminal = crate::config::session::uses_harness_model_report(
        settings.harness.as_deref(),
        settings.wrapper.as_deref(),
    );
    let effective = if from_terminal {
        settings.base_model.as_deref()
    } else {
        settings
            .model_override
            .value()
            .or(settings.base_model.as_deref())
    };
    let Some(value) = effective else {
        return if !from_terminal && settings.model_override.is_reported() {
            "Harness default".to_owned()
        } else {
            "Model not reported".to_owned()
        };
    };
    let row = if from_terminal {
        crate::config::session::reported_model_option(&settings.model_options, value, |row| {
            (&row.id, row.model.as_deref())
        })
        .and_then(|index| settings.model_options.get(index))
    } else {
        settings
            .model_options
            .iter()
            .find(|row| row.id == value || row.model.as_deref() == Some(value))
    };
    row.map_or_else(
        || value.to_owned(),
        |option| {
            option
                .display_name
                .clone()
                .or_else(|| option.model.clone())
                .unwrap_or_else(|| option.id.clone())
        },
    )
}

/// The reasoning-effort label of a configuration.
#[must_use]
pub fn effort_label(settings: &SessionSettings) -> String {
    match &settings.reasoning_effort {
        ReportedValue::Value { value } => capitalized(value),
        ReportedValue::HarnessDefault => "Harness default".to_owned(),
        ReportedValue::NotReported => "Not reported".to_owned(),
    }
}

fn detail(id: &str, title: &str, text: &str) -> DetailSection {
    DetailSection::new(id, title, prefix_chars(text, SECTION_DETAIL_CHARS), false)
}

fn string_field<'a>(fields: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    fields.get(key).and_then(Value::as_str)
}

/// The session activity sections derived from the event state, in display order.
#[must_use]
pub fn sections(state: &SessionEventState) -> Vec<EventSection> {
    let mut result = Vec::new();
    status_sections(state, &mut result);
    background_section(state, &mut result);
    usage_section(state, &mut result);
    todo_section(state, &mut result);
    startup_sections(state, &mut result);
    presence_section(state, &mut result);
    resource_sections(state, &mut result);
    child_sections(state, &mut result);
    changed_file_sections(state, &mut result);
    if let Some(quick) = &state.quick_answer {
        let mut details = vec![
            detail("question", "Question", &quick.question),
            detail("answer", "Answer", &quick.answer),
        ];
        if quick.truncated {
            details.push(detail("truncated", "Truncated", "true"));
        }
        result.push(
            EventSection::new(
                "quick-answer",
                "Claude Quick Answer",
                quick.question.clone(),
            )
            .with_details(details),
        );
    }
    if let Some(target) = &state.superseded_by {
        let mut section = EventSection::new(
            "superseded",
            "Session continued elsewhere",
            "Open the new session. Your draft stays in this conversation.",
        );
        section.session_id = Some(target.clone());
        result.push(section);
    }
    result
}

fn status_sections(state: &SessionEventState, result: &mut Vec<EventSection>) {
    if let Some(status) = &state.status {
        let details = state
            .background_task_count
            .map(|count| vec![detail("background", "Background tasks", &count.to_string())])
            .unwrap_or_default();
        result.push(
            EventSection::new("status", "Session", capitalized(status)).with_details(details),
        );
    }
    if let Some(mode) = &state.collaboration_mode {
        result.push(EventSection::new(
            "collaboration",
            "Collaboration mode",
            capitalized(mode),
        ));
    }
    if let Some(mode) = &state.permission_mode {
        result.push(
            EventSection::new("permission", "Permission mode", capitalized(mode))
                .with_details(vec![detail(REPORTED_MODE_DETAIL, "Mode", mode)]),
        );
    }
    if let Some(mode) = &state.approval_mode {
        result.push(
            EventSection::new(
                "approval",
                "Approval mode",
                capitalized(&mode.replace('-', " ")),
            )
            .with_details(vec![detail(REPORTED_MODE_DETAIL, "Mode", mode)]),
        );
    }
}

/// The running background shells (web `BackgroundTaskIndicator`): one detail per named shell,
/// titled by its description or command, with the command as its text. The count is
/// authoritative: a longer list is cut to it, and an `undetailed` detail counts the rest.
fn background_section(state: &SessionEventState, result: &mut Vec<EventSection>) {
    let count = state.background_task_count.unwrap_or_default();
    if count == 0 {
        return;
    }
    let plural = if count == 1 { "" } else { "s" };
    let summary = format!("{count} background task{plural}");
    let tasks = state.background_tasks.as_deref().unwrap_or_default();
    let shown = tasks
        .iter()
        .take(usize::try_from(count).unwrap_or(usize::MAX));
    let mut details: Vec<DetailSection> = shown
        .enumerate()
        .map(|(index, task)| {
            let trimmed = |text: &Option<String>| {
                text.as_deref()
                    .map(str::trim)
                    .filter(|text| !text.is_empty())
                    .map(str::to_owned)
            };
            let command = trimmed(&task.command);
            let title = trimmed(&task.description)
                .or_else(|| command.clone())
                .unwrap_or_else(|| "Background task".to_owned());
            let id = task.id.clone().unwrap_or_else(|| format!("task-{index}"));
            let text = command
                .filter(|command| *command != title)
                .unwrap_or_default();
            DetailSection::new(
                &id,
                &bounded(&title, TITLE_CHARS),
                prefix_chars(&text, SECTION_DETAIL_CHARS),
                true,
            )
        })
        .collect();
    let undetailed = count.saturating_sub(u64::try_from(details.len()).unwrap_or(u64::MAX));
    if undetailed > 0 {
        let text = if details.is_empty() {
            format!("{summary} \u{2014} details unavailable")
        } else {
            format!("+{undetailed} more \u{2014} details unavailable")
        };
        details.push(detail("undetailed", "", &text));
    }
    result.push(
        EventSection::new("background-tasks", "Background tasks", summary).with_details(details),
    );
}

fn usage_section(state: &SessionEventState, result: &mut Vec<EventSection>) {
    let mut details = Vec::new();
    if let Some(tokens) = state.context_tokens {
        details.push(detail(
            "context_tokens",
            "Context tokens",
            &tokens.to_string(),
        ));
    }
    if let Some(window) = state.context_window {
        details.push(detail(
            "context_window",
            "Context window",
            &window.to_string(),
        ));
    }
    if let Some(cost) = state.total_cost_usd {
        details.push(detail(
            "total_cost_usd",
            "Total cost (USD)",
            &swift_number(cost),
        ));
    }
    if let Some(models) = &state.usage_by_model {
        let lines: Vec<String> = models
            .iter()
            .map(|(model, usage)| model_usage_line(model, usage))
            .collect();
        details.push(detail(
            "usage_by_model",
            "Usage by model",
            &lines.join("\n"),
        ));
        if let Some(model) = model_in_use(models) {
            details.push(detail("model_in_use", "Model in use", model));
        }
    }
    overview_details(state, &mut details);
    if details.is_empty() {
        return;
    }
    let summary = state.context_tokens.map_or_else(
        || "Reported usage".to_owned(),
        |tokens| format!("{tokens} context tokens"),
    );
    result.push(EventSection::new("usage", "Usage", summary).with_details(details));
}

/// The session overview's rows, as the web's `SessionOverview`: the session's cost, each
/// model's cost (`model<TAB>cost`, most expensive first, unpriced last with no cost), and the
/// tokens of every model when each reports a total.
fn overview_details(state: &SessionEventState, details: &mut Vec<DetailSection>) {
    if let Some(cost) = state.total_cost_usd {
        details.push(detail("overview_cost", "Session cost", &dollars(cost)));
    }
    let Some(models) = state
        .usage_by_model
        .as_ref()
        .filter(|models| !models.is_empty())
    else {
        return;
    };
    let mut ranked: Vec<(&String, &ModelUsage)> = models.iter().collect();
    ranked.sort_by(|(_, left), (_, right)| {
        right
            .total_cost_usd
            .unwrap_or(-1.0)
            .total_cmp(&left.total_cost_usd.unwrap_or(-1.0))
    });
    let lines: Vec<String> = ranked
        .iter()
        .map(|(model, usage)| {
            format!(
                "{model}\t{}",
                usage.total_cost_usd.map(dollars).unwrap_or_default()
            )
        })
        .collect();
    details.push(detail(
        "overview_models",
        "Cost by model",
        &lines.join("\n"),
    ));
    let tokens = models.values().try_fold(0_u64, |sum, usage| {
        usage.total_tokens.map(|tokens| sum.saturating_add(tokens))
    });
    if let Some(tokens) = tokens {
        details.push(detail("overview_tokens", "Tokens", &tokens.to_string()));
    }
}

/// The model the session has run on most, by tokens: what to call its model when neither the
/// user nor the server names one. The first by name settles a tie.
fn model_in_use(models: &std::collections::BTreeMap<String, ModelUsage>) -> Option<&str> {
    let tokens = |usage: &ModelUsage| {
        usage.total_tokens.unwrap_or_else(|| {
            usage
                .input_tokens
                .unwrap_or(0)
                .saturating_add(usage.output_tokens.unwrap_or(0))
        })
    };
    models
        .iter()
        .rev()
        .max_by_key(|(_, usage)| tokens(usage))
        .map(|(model, _)| model.as_str())
}

/// One model's usage as a person reads it: `gpt-5: 8,303 input · 120 output · $0.04`. A total
/// shows only when the server did not split it into input and output.
fn model_usage_line(model: &str, usage: &ModelUsage) -> String {
    let split = usage.input_tokens.is_some() || usage.output_tokens.is_some();
    let counts = [
        (usage.input_tokens, "input"),
        (usage.output_tokens, "output"),
        (usage.total_tokens.filter(|_| !split), "tokens"),
        (
            usage.cache_read_input_tokens.filter(|count| *count > 0),
            "cache read",
        ),
        (
            usage.cache_creation_input_tokens.filter(|count| *count > 0),
            "cache write",
        ),
    ];
    let mut parts: Vec<String> = counts
        .iter()
        .filter_map(|(count, label)| count.map(|count| format!("{} {label}", grouped(count))))
        .collect();
    parts.extend(usage.total_cost_usd.map(dollars));
    if parts.is_empty() {
        model.to_owned()
    } else {
        format!("{model}: {}", parts.join(" \u{b7} "))
    }
}

/// `8303` as `8,303`.
fn grouped(count: u64) -> String {
    let digits = count.to_string();
    let mut result = String::with_capacity(digits.len() + digits.len() / 3);
    for (index, digit) in digits.chars().enumerate() {
        if index > 0 && (digits.len() - index).is_multiple_of(3) {
            result.push(',');
        }
        result.push(digit);
    }
    result
}

/// A cost in cents, or `<$0.01` when rounding would read as free.
fn dollars(cost: f64) -> String {
    if cost > 0.0 && cost < 0.01 {
        "<$0.01".to_owned()
    } else {
        format!("${cost:.2}")
    }
}

fn todo_section(state: &SessionEventState, result: &mut Vec<EventSection>) {
    let Some(todos) = &state.todos else { return };
    let completed = todos
        .iter()
        .filter(|todo| todo.status.as_str() == "completed")
        .count();
    // Each detail is keyed by the task's own key, as the server's task markers name it.
    let details = todos
        .iter()
        .take(SECTION_ENTRIES)
        .map(|todo| {
            let status = todo.status.as_str();
            let heading = format!("{}: {}", type_title(status), todo.content);
            let text = if status == "in_progress" {
                todo.active_form.as_deref().unwrap_or(&todo.content)
            } else {
                &todo.content
            };
            detail(&todo.key, &heading, text)
        })
        .collect();
    let summary = format!("{completed} of {} complete", todos.len());
    result.push(EventSection::new("todos", "Tasks", summary).with_details(details));
}

fn startup_sections(state: &SessionEventState, result: &mut Vec<EventSection>) {
    if state.terminal_pending == Some(true) {
        result.push(EventSection::new(
            "terminal-pending",
            "Terminal",
            "Starting terminal…",
        ));
    }
    if let Some(sandbox) = &state.sandbox {
        let details = sandbox
            .error
            .as_deref()
            .map(|error| vec![detail("error", "Error", error)])
            .unwrap_or_default();
        result.push(
            EventSection::new(
                "sandbox",
                "Environment startup",
                capitalized(sandbox.stage.as_str()),
            )
            .with_details(details),
        );
    }
    if let Some(servers) = state
        .mcp_startup
        .as_ref()
        .filter(|servers| !servers.is_empty())
    {
        let details = servers
            .iter()
            .take(SECTION_ENTRIES)
            .map(|(name, server)| {
                let mut text = server.status.as_str().to_owned();
                if let Some(error) = &server.error {
                    text.push('\n');
                    text.push_str(error);
                }
                detail(name, name, &text)
            })
            .collect();
        let summary = format!("{} servers", servers.len());
        result.push(EventSection::new("mcp", "MCP servers", summary).with_details(details));
    }
    if let Some(section) = startup_line(state) {
        result.push(section);
    }
}

/// How many still-starting MCP servers the startup line names before "…".
const MCP_STARTING_NAMES_SHOWN: usize = 3;
/// The detail holding a mode's raw value, for clients that compare it with their mode menus.
const REPORTED_MODE_DETAIL: &str = "mode";

/// The transcript's startup line (`startup`): a failed sandbox launch, the sandbox's in-flight
/// stage, or the MCP servers still starting. Its `state` detail is `failed` or `progress`.
fn startup_line(state: &SessionEventState) -> Option<EventSection> {
    let line = |text: String, failed: bool, error: Option<&str>| {
        let mut details = vec![detail(
            "state",
            "State",
            if failed { "failed" } else { "progress" },
        )];
        details.extend(error.map(|error| detail("error", "Error", error)));
        EventSection::new("startup", "Startup", text).with_details(details)
    };
    if let Some(sandbox) = &state.sandbox
        && let Some(stage) = LaunchStage::of(&sandbox.stage)
        && stage != LaunchStage::Ready
    {
        let label = stage.label();
        if stage == LaunchStage::Failed {
            return Some(line(label.to_owned(), true, sandbox.error.as_deref()));
        }
        return Some(line(format!("{label}\u{2026}"), false, None));
    }
    let servers = state.mcp_startup.as_ref()?;
    let starting: Vec<&str> = servers
        .iter()
        .filter(|(_, server)| server.status == McpStartupStatus::Starting)
        .map(|(name, _)| name.as_str())
        .collect();
    let first = starting.first()?;
    let text = if servers.len() == 1 {
        format!("Starting MCP server: {first}\u{2026}")
    } else {
        let mut shown = starting
            .iter()
            .take(MCP_STARTING_NAMES_SHOWN)
            .copied()
            .collect::<Vec<_>>();
        if starting.len() > MCP_STARTING_NAMES_SHOWN {
            shown.push("\u{2026}");
        }
        format!(
            "Starting MCP servers ({}/{}): {}",
            servers.len() - starting.len(),
            servers.len(),
            shown.join(", ")
        )
    };
    Some(line(text, false, None))
}

fn presence_section(state: &SessionEventState, result: &mut Vec<EventSection>) {
    let Some(viewers) = &state.viewers else {
        return;
    };
    let details = viewers
        .iter()
        .take(SECTION_ENTRIES)
        .enumerate()
        .map(|(index, viewer)| {
            let text = if viewer.idle { "Idle" } else { "Active" };
            detail(&format!("viewer-{index}"), &viewer.user_id, text)
        })
        .collect();
    let summary = format!("{} connected", viewers.len());
    result.push(EventSection::new("presence", "Viewers", summary).with_details(details));
}

fn resource_sections(state: &SessionEventState, result: &mut Vec<EventSection>) {
    let Some(resources) = &state.resources else {
        return;
    };
    for (id, resource) in resources {
        let kind = string_field(resource, "type").unwrap_or("Resource");
        let active = state
            .terminal_activity
            .as_ref()
            .is_some_and(|terminals| terminals.contains(id));
        let mut details = vec![detail("id", "Resource ID", id)];
        if let Some(metadata) = resource.get("metadata").and_then(Value::as_object) {
            for key in ["cwd", "command", "path", "description", "environment"] {
                if let Some(value) = metadata.get(key) {
                    let text = display::safe_display_text(value);
                    details.push(detail(key, &capitalized(key), &text));
                }
            }
        }
        let title = string_field(resource, "name").map_or_else(|| capitalized(kind), str::to_owned);
        let summary = if active {
            "Terminal output received".to_owned()
        } else {
            capitalized(kind)
        };
        result.push(
            EventSection::new(&format!("resource-{id}"), &title, summary).with_details(details),
        );
    }
}

fn child_sections(state: &SessionEventState, result: &mut Vec<EventSection>) {
    let Some(children) = &state.children else {
        return;
    };
    for (id, child) in super::children::ordered(children) {
        result.push(super::children::child_section(id, child));
    }
}

fn changed_file_sections(state: &SessionEventState, result: &mut Vec<EventSection>) {
    let Some(environments) = &state.changed_files else {
        return;
    };
    for (id, files) in environments {
        let (summary, details) = match files {
            ChangedFiles::Loading => ("Loading changed files…".to_owned(), Vec::new()),
            ChangedFiles::Failed { message } => (message.clone(), Vec::new()),
            ChangedFiles::Loaded { entries } => (
                if entries.len() == 1 {
                    format!("1 file in {id}")
                } else {
                    format!("{} files in {id}", entries.len())
                },
                entries
                    .iter()
                    .take(SECTION_ENTRIES)
                    .enumerate()
                    .map(|(index, file)| detail(&format!("file-{index}"), &file.path, &file.status))
                    .collect(),
            ),
        };
        result.push(
            EventSection::new(&format!("files-{id}"), "Changed files", summary)
                .with_details(details),
        );
    }
}
