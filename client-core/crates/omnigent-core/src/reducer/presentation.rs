//! Presentation helpers: bounded display text, session sections and configuration labels.

use omnigent_protocol::display;
use omnigent_protocol::sessions::{McpStartupStatus, ModelUsage};
use serde_json::{Map, Value};

use super::state::{
    ChangedFiles, DetailSection, ReportedValue, Row, SessionEventState, SessionSettings,
};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_structs, table};
use crate::sandbox_state::LaunchStage;

pub_consts! {
    pub(super) const SUMMARY_CHARS: usize = 320;
    pub(super) const TITLE_CHARS: usize = 200;
    pub(super) const SECTION_DETAIL_CHARS: usize = 16_384;
    pub(super) const SECTION_ENTRIES: usize = 500;
    const MCP_STARTING_NAMES_SHOWN: usize = 3;
    const REPORTED_MODE_DETAIL: &str = "mode";
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct EventSection { pub id: String, pub title: String, pub summary: String, pub details: Vec<DetailSection>, pub session_id: Option<String> }
}

impl EventSection {
    methods! {
        pub(super) fn new(id: &str, title: &str, summary: impl Into<String>) -> Self {
            build! { Self { id: id.to_owned(), title: title.to_owned(), summary: summary.into(), details: Vec::new(), session_id: None } }
        }
        fn with_details(mut self, details: Vec<DetailSection>) -> Self { self.details = details; self }
    }
}

fn string_field<'a>(fields: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    fields.get(key).and_then(Value::as_str)
}

methods! {
    #[must_use] pub(super) fn bounded(text: &str, limit: usize) -> String { display::bounded(text, limit) }
    #[must_use] pub(super) fn prefix_chars(text: &str, limit: usize) -> String { text.chars().take(limit).collect() }
    #[must_use] pub fn capitalized(text: &str) -> String => "Foundation's `String.capitalized`: the first letter of each word upper-cased, the rest lower." {
        let (mut out, mut start) = (String::with_capacity(text.len()), true);
        for c in text.chars() {
            if start { out.extend(c.to_uppercase()); } else { out.extend(c.to_lowercase()); }
            start = c.is_whitespace();
        }
        out
    }
    #[must_use] pub(super) fn type_title(item_type: &str) -> String { capitalized(&item_type.replace('_', " ")) }
    #[must_use] pub fn fingerprint(text: &str) -> u64 => "64-bit FNV-1a of the UTF-8 bytes: stable ids for event rows." {
        text.bytes().fold(14_695_981_039_346_656_037_u64, |h, b| (h ^ u64::from(b)).wrapping_mul(1_099_511_628_211))
    }
    #[must_use] pub(super) fn swift_number(value: f64) -> String {
        choose! { value.is_finite() && value.fract() == 0.0 => format!("{value:.1}"); format!("{value}") }
    }
    #[must_use] pub fn display_text(row: &Row) -> String => "Everything a row shows, joined: text, activity title and summary, and detail texts." {
        let mut parts = vec![row.text.clone()];
        if let Some(a) = &row.activity {
            parts.extend([a.title.clone(), a.summary.clone()]);
            parts.extend(a.details.iter().map(|d| d.text.clone()));
        } else { parts.extend([String::new(), String::new()]); }
        parts.join("\n")
    }
    #[must_use] pub fn model_label(settings: &SessionSettings) -> String => "The model label of a configuration." {
        if settings.routing_mode.as_deref() == Some("on") { return "Smart routing".to_owned(); }
        let from_terminal = crate::config::session::uses_harness_model_report(settings.harness.as_deref(), settings.wrapper.as_deref());
        let effective = choose! { from_terminal => settings.base_model.as_deref(); settings.model_override.value().or(settings.base_model.as_deref()) };
        let Some(value) = effective else {
            return choose! { !from_terminal && settings.model_override.is_reported() => "Harness default"; "Model not reported" }.to_owned();
        };
        let row = if from_terminal {
            crate::config::session::reported_model_option(&settings.model_options, value, |r| (&r.id, r.model.as_deref())).and_then(|i| settings.model_options.get(i))
        } else {
            settings.model_options.iter().find(|r| r.id == value || r.model.as_deref() == Some(value))
        };
        row.map_or_else(|| value.to_owned(), |o| o.display_name.clone().or_else(|| o.model.clone()).unwrap_or_else(|| o.id.clone()))
    }
    #[must_use] pub fn effort_label(settings: &SessionSettings) -> String => "The reasoning-effort label of a configuration." {
        lut! { &settings.reasoning_effort;
            ReportedValue::Value { value } => capitalized(value);
            ReportedValue::HarnessDefault => "Harness default".to_owned();
            ReportedValue::NotReported => "Not reported".to_owned();
        }
    }
    fn detail(id: &str, title: &str, text: &str) -> DetailSection { DetailSection::new(id, title, prefix_chars(text, SECTION_DETAIL_CHARS), false) }
    #[must_use] pub fn sections(state: &SessionEventState) -> Vec<EventSection> => "The session activity sections derived from the event state, in display order." {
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
        if let Some(q) = &state.quick_answer {
            let mut details = vec![detail("question", "Question", &q.question), detail("answer", "Answer", &q.answer)];
            if q.truncated { details.push(detail("truncated", "Truncated", "true")); }
            result.push(EventSection::new("quick-answer", "Claude Quick Answer", q.question.clone()).with_details(details));
        }
        if let Some(target) = &state.superseded_by {
            let mut s = EventSection::new("superseded", "Session continued elsewhere", "Open the new session. Your draft stays in this conversation.");
            s.session_id = Some(target.clone());
            result.push(s);
        }
        result
    }
    fn status_sections(state: &SessionEventState, result: &mut Vec<EventSection>) {
        if let Some(s) = &state.status {
            let details = state.background_task_count.map(|n| vec![detail("background", "Background tasks", &n.to_string())]).unwrap_or_default();
            result.push(EventSection::new("status", "Session", capitalized(s)).with_details(details));
        }
        if let Some(m) = &state.collaboration_mode { result.push(EventSection::new("collaboration", "Collaboration mode", capitalized(m))); }
        if let Some(m) = &state.permission_mode { result.push(EventSection::new("permission", "Permission mode", capitalized(m)).with_details(vec![detail(REPORTED_MODE_DETAIL, "Mode", m)])); }
        if let Some(m) = &state.approval_mode { result.push(EventSection::new("approval", "Approval mode", capitalized(&m.replace('-', " "))).with_details(vec![detail(REPORTED_MODE_DETAIL, "Mode", m)])); }
    }
    fn background_section(state: &SessionEventState, result: &mut Vec<EventSection>) {
        let count = state.background_task_count.unwrap_or_default();
        if count == 0 { return; }
        let summary = format!("{count} background task{}", choose! { count == 1 => ""; "s" });
        let tasks = state.background_tasks.as_deref().unwrap_or_default();
        let mut details: Vec<DetailSection> = tasks.iter().take(usize::try_from(count).unwrap_or(usize::MAX)).enumerate().map(|(i, task)| {
            let trimmed = |t: &Option<String>| t.as_deref().map(str::trim).filter(|s| !s.is_empty()).map(str::to_owned);
            let cmd = trimmed(&task.command);
            let title = trimmed(&task.description).or_else(|| cmd.clone()).unwrap_or_else(|| "Background task".to_owned());
            let id = task.id.clone().unwrap_or_else(|| format!("task-{i}"));
            let text = cmd.filter(|c| *c != title).unwrap_or_default();
            DetailSection::new(&id, &bounded(&title, TITLE_CHARS), prefix_chars(&text, SECTION_DETAIL_CHARS), true)
        }).collect();
        let undetailed = count.saturating_sub(u64::try_from(details.len()).unwrap_or(u64::MAX));
        if undetailed > 0 {
            let text = choose! { details.is_empty() => format!("{summary} \u{2014} details unavailable"); format!("+{undetailed} more \u{2014} details unavailable") };
            details.push(detail("undetailed", "", &text));
        }
        result.push(EventSection::new("background-tasks", "Background tasks", summary).with_details(details));
    }
    fn usage_section(state: &SessionEventState, result: &mut Vec<EventSection>) {
        let mut details = Vec::new();
        if let Some(n) = state.context_tokens { details.push(detail("context_tokens", "Context tokens", &n.to_string())); }
        if let Some(n) = state.context_window { details.push(detail("context_window", "Context window", &n.to_string())); }
        if let Some(c) = state.total_cost_usd { details.push(detail("total_cost_usd", "Total cost (USD)", &swift_number(c))); }
        if let Some(models) = &state.usage_by_model {
            let lines: Vec<String> = models.iter().map(|(m, u)| model_usage_line(m, u)).collect();
            details.push(detail("usage_by_model", "Usage by model", &lines.join("\n")));
            if let Some(model) = model_in_use(models) { details.push(detail("model_in_use", "Model in use", model)); }
        }
        overview_details(state, &mut details);
        if details.is_empty() { return; }
        let summary = state.context_tokens.map_or_else(|| "Reported usage".to_owned(), |n| format!("{n} context tokens"));
        result.push(EventSection::new("usage", "Usage", summary).with_details(details));
    }
    fn overview_details(state: &SessionEventState, details: &mut Vec<DetailSection>) {
        if let Some(c) = state.total_cost_usd { details.push(detail("overview_cost", "Session cost", &dollars(c))); }
        let Some(models) = state.usage_by_model.as_ref().filter(|m| !m.is_empty()) else { return; };
        let mut ranked: Vec<(&String, &ModelUsage)> = models.iter().collect();
        ranked.sort_by(|(_, l), (_, r)| r.total_cost_usd.unwrap_or(-1.0).total_cmp(&l.total_cost_usd.unwrap_or(-1.0)));
        let lines: Vec<String> = ranked.iter().map(|(m, u)| format!("{m}\t{}", u.total_cost_usd.map(dollars).unwrap_or_default())).collect();
        details.push(detail("overview_models", "Cost by model", &lines.join("\n")));
        if let Some(tokens) = models.values().try_fold(0_u64, |sum, u| u.total_tokens.map(|n| sum.saturating_add(n))) {
            details.push(detail("overview_tokens", "Tokens", &tokens.to_string()));
        }
    }
    fn model_in_use(models: &std::collections::BTreeMap<String, ModelUsage>) -> Option<&str> {
        let tokens = |u: &ModelUsage| u.total_tokens.unwrap_or_else(|| u.input_tokens.unwrap_or(0).saturating_add(u.output_tokens.unwrap_or(0)));
        models.iter().rev().max_by_key(|(_, u)| tokens(u)).map(|(m, _)| m.as_str())
    }
    fn model_usage_line(model: &str, u: &ModelUsage) -> String {
        let split = u.input_tokens.is_some() || u.output_tokens.is_some();
        let counts = table! {
            (u.input_tokens, "input"), (u.output_tokens, "output"), (u.total_tokens.filter(|_| !split), "tokens"),
            (u.cache_read_input_tokens.filter(|n| *n > 0), "cache read"), (u.cache_creation_input_tokens.filter(|n| *n > 0), "cache write"),
        };
        let mut parts: Vec<String> = counts.iter().filter_map(|(n, l)| n.map(|n| format!("{} {l}", crate::slash::grouped(n)))).collect();
        parts.extend(u.total_cost_usd.map(dollars));
        choose! { parts.is_empty() => model.to_owned(); format!("{model}: {}", parts.join(" \u{b7} ")) }
    }
    fn dollars(cost: f64) -> String { choose! { cost > 0.0 && cost < 0.01 => "<$0.01".to_owned(); format!("${cost:.2}") } }
    fn todo_section(state: &SessionEventState, result: &mut Vec<EventSection>) {
        let Some(todos) = &state.todos else { return; };
        let completed = todos.iter().filter(|t| t.status.as_str() == "completed").count();
        let details = todos.iter().take(SECTION_ENTRIES).map(|t| {
            let st = t.status.as_str();
            let text = choose! { st == "in_progress" => t.active_form.as_deref().unwrap_or(&t.content); &t.content };
            detail(&t.key, &format!("{}: {}", type_title(st), t.content), text)
        }).collect();
        result.push(EventSection::new("todos", "Tasks", format!("{completed} of {} complete", todos.len())).with_details(details));
    }
    fn startup_sections(state: &SessionEventState, result: &mut Vec<EventSection>) {
        if state.terminal_pending == Some(true) { result.push(EventSection::new("terminal-pending", "Terminal", "Starting terminal…")); }
        if let Some(sb) = &state.sandbox {
            let details = sb.error.as_deref().map(|e| vec![detail("error", "Error", e)]).unwrap_or_default();
            result.push(EventSection::new("sandbox", "Environment startup", capitalized(sb.stage.as_str())).with_details(details));
        }
        if let Some(servers) = state.mcp_startup.as_ref().filter(|s| !s.is_empty()) {
            let details = servers.iter().take(SECTION_ENTRIES).map(|(name, s)| {
                let mut text = s.status.as_str().to_owned();
                if let Some(e) = &s.error { text.push('\n'); text.push_str(e); }
                detail(name, name, &text)
            }).collect();
            result.push(EventSection::new("mcp", "MCP servers", format!("{} servers", servers.len())).with_details(details));
        }
        if let Some(section) = startup_line(state) { result.push(section); }
    }
    fn startup_line(state: &SessionEventState) -> Option<EventSection> {
        let line = |text: String, failed: bool, error: Option<&str>| {
            let mut details = vec![detail("state", "State", choose! { failed => "failed"; "progress" })];
            details.extend(error.map(|e| detail("error", "Error", e)));
            EventSection::new("startup", "Startup", text).with_details(details)
        };
        if let Some(sb) = &state.sandbox && let Some(stage) = LaunchStage::of(&sb.stage) && stage != LaunchStage::Ready {
            let label = stage.label();
            return Some(choose! { stage == LaunchStage::Failed => line(label.to_owned(), true, sb.error.as_deref()); line(format!("{label}\u{2026}"), false, None) });
        }
        let servers = state.mcp_startup.as_ref()?;
        let starting: Vec<&str> = servers.iter().filter(|(_, s)| s.status == McpStartupStatus::Starting).map(|(n, _)| n.as_str()).collect();
        let first = starting.first()?;
        let text = if servers.len() == 1 {
            format!("Starting MCP server: {first}\u{2026}")
        } else {
            let mut shown: Vec<&str> = starting.iter().take(MCP_STARTING_NAMES_SHOWN).copied().collect();
            if starting.len() > MCP_STARTING_NAMES_SHOWN { shown.push("\u{2026}"); }
            format!("Starting MCP servers ({}/{}): {}", servers.len() - starting.len(), servers.len(), shown.join(", "))
        };
        Some(line(text, false, None))
    }
    fn presence_section(state: &SessionEventState, result: &mut Vec<EventSection>) {
        let Some(viewers) = &state.viewers else { return; };
        let details = viewers.iter().take(SECTION_ENTRIES).enumerate()
            .map(|(i, v)| detail(&format!("viewer-{i}"), &v.user_id, choose! { v.idle => "Idle"; "Active" })).collect();
        result.push(EventSection::new("presence", "Viewers", format!("{} connected", viewers.len())).with_details(details));
    }
    fn resource_sections(state: &SessionEventState, result: &mut Vec<EventSection>) {
        let Some(resources) = &state.resources else { return; };
        for (id, r) in resources {
            let kind = string_field(r, "type").unwrap_or("Resource");
            let active = state.terminal_activity.as_ref().is_some_and(|t| t.contains(id));
            let mut details = vec![detail("id", "Resource ID", id)];
            if let Some(meta) = r.get("metadata").and_then(Value::as_object) {
                for key in ["cwd", "command", "path", "description", "environment"] {
                    if let Some(v) = meta.get(key) { details.push(detail(key, &capitalized(key), &display::safe_display_text(v))); }
                }
            }
            let title = string_field(r, "name").map_or_else(|| capitalized(kind), str::to_owned);
            let summary = choose! { active => "Terminal output received".to_owned(); capitalized(kind) };
            result.push(EventSection::new(&format!("resource-{id}"), &title, summary).with_details(details));
        }
    }
    fn child_sections(state: &SessionEventState, result: &mut Vec<EventSection>) {
        let Some(children) = &state.children else { return; };
        result.extend(super::children::ordered(children).into_iter().map(|(id, c)| super::children::child_section(id, c)));
    }
    fn changed_file_sections(state: &SessionEventState, result: &mut Vec<EventSection>) {
        let Some(envs) = &state.changed_files else { return; };
        for (id, files) in envs {
            let (summary, details) = match files {
                ChangedFiles::Loading => ("Loading changed files…".to_owned(), Vec::new()),
                ChangedFiles::Failed { message } => (message.clone(), Vec::new()),
                ChangedFiles::Loaded { entries } => (
                    choose! { entries.len() == 1 => format!("1 file in {id}"); format!("{} files in {id}", entries.len()) },
                    entries.iter().take(SECTION_ENTRIES).enumerate().map(|(i, f)| detail(&format!("file-{i}"), &f.path, &f.status)).collect(),
                ),
            };
            result.push(EventSection::new(&format!("files-{id}"), "Changed files", summary).with_details(details));
        }
    }
}
