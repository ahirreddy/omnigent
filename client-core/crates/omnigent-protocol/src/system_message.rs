//! Runtime text the server writes into user-role messages.

use crate::content::{ContentPart, TextPartKind};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SystemMessageKind {
    TaskCompleted,
    TaskFailed,
    TaskCancelled,
    TimerFired,
    TerminalIdle,
    SubagentWake,
    SessionResumed,
    Interrupted,
    Generic,
}

impl SystemMessageKind {
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::TaskCompleted => "task_completed",
            Self::TaskFailed => "task_failed",
            Self::TaskCancelled => "task_cancelled",
            Self::TimerFired => "timer_fired",
            Self::TerminalIdle => "terminal_idle",
            Self::SubagentWake => "subagent_wake",
            Self::SessionResumed => "session_resumed",
            Self::Interrupted => "interrupted",
            Self::Generic => "generic",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SystemMessage {
    pub kind: SystemMessageKind,
    pub label: String,
    pub body: String,
}

impl SystemMessage {
    fn new(kind: SystemMessageKind, label: impl Into<String>, body: &str) -> Self {
        Self {
            kind,
            label: label.into(),
            body: body.to_owned(),
        }
    }
}

const INTERRUPT_RECORDS: [&str; 2] = [
    "[Request interrupted by user]",
    "[Request interrupted by user for tool use]",
];
const HEADER_OPEN: &str = "[System: ";
const SESSION_RESUMED: &str = "[System: session resumed]";
const TASK_STATUSES: [&str; 3] = ["completed", "failed", "cancelled"];
const SUBAGENT_WAKE_TAIL: &str = " waiting in inbox. Call sys_read_inbox to collect.";

#[must_use]
pub fn parse_system_message(text: &str) -> Option<SystemMessage> {
    let (first_line, body) = text.split_once('\n').unwrap_or((text, ""));
    if first_line == SESSION_RESUMED {
        return Some(SystemMessage::new(
            SystemMessageKind::SessionResumed,
            "Session resumed",
            body,
        ));
    }
    if INTERRUPT_RECORDS.contains(&first_line) {
        return Some(SystemMessage::new(
            SystemMessageKind::Interrupted,
            "Interrupted",
            "",
        ));
    }
    let inner = first_line.strip_prefix(HEADER_OPEN)?.strip_suffix(']')?;
    if inner.is_empty() || inner.contains(['\r', '\u{2028}', '\u{2029}']) {
        return None;
    }
    if inner == "interrupted" {
        return Some(SystemMessage::new(
            SystemMessageKind::Interrupted,
            "Interrupted",
            body,
        ));
    }
    Some(
        task_notice(inner, body)
            .or_else(|| background_task_notice(inner, body))
            .or_else(|| timer_notice(inner, body))
            .or_else(|| terminal_notice(inner))
            .or_else(|| subagent_wake(inner, body))
            .unwrap_or_else(|| SystemMessage::new(SystemMessageKind::Generic, inner, body)),
    )
}

#[must_use]
pub fn without_attached_markers(text: &str) -> String {
    let (mut kept, mut rest) = (String::with_capacity(text.len()), text);
    while let Some(at) = rest.find("[Attached") {
        let (before, marker) = rest.split_at_checked(at).unwrap_or((rest, ""));
        let after_marker = marker
            .strip_prefix("[Attached")
            .and_then(|s| s.strip_prefix(':').or_else(|| s.strip_prefix(" file:")))
            .and_then(|s| s.find(']').and_then(|end| s.get(end + 1..)));
        kept.push_str(before);
        if let Some(after) = after_marker {
            rest = after.trim_start();
        } else {
            kept.push_str("[Attached");
            rest = marker.get("[Attached".len()..).unwrap_or_default();
        }
    }
    kept.push_str(rest);
    kept.trim().to_owned()
}

fn token(text: &str) -> Option<(&str, &str)> {
    let end = text.find(char::is_whitespace).unwrap_or(text.len());
    let (tok, rest) = text.split_at_checked(end)?;
    (!tok.is_empty()).then_some((tok, rest))
}

fn task_status_kind(status: &str) -> Option<SystemMessageKind> {
    match status {
        "completed" => Some(SystemMessageKind::TaskCompleted),
        "failed" => Some(SystemMessageKind::TaskFailed),
        "cancelled" => Some(SystemMessageKind::TaskCancelled),
        _ => None,
    }
}

fn task_notice(inner: &str, body: &str) -> Option<SystemMessage> {
    let (id, rest) = token(inner.strip_prefix("task ")?)?;
    let (kind, status) = rest.strip_prefix(" (")?.split_once(") ")?;
    let kind_label = match kind {
        "tool" => "Tool",
        "sub_agent" => "Sub-agent",
        "client_tool" => "Client tool",
        _ => return None,
    };
    let msg_kind = task_status_kind(status)?;
    let msg_body = if msg_kind == SystemMessageKind::TaskCancelled {
        ""
    } else {
        body
    };
    Some(SystemMessage::new(
        msg_kind,
        format!("{kind_label} {id} {status}"),
        msg_body,
    ))
}

fn background_task_notice(inner: &str, body: &str) -> Option<SystemMessage> {
    let (_, rest) = token(inner.strip_prefix("background task ")?)?;
    let status = rest.strip_prefix(' ')?;
    let kind = if status == "finished" {
        SystemMessageKind::Generic
    } else {
        task_status_kind(status)?
    };
    Some(SystemMessage::new(
        kind,
        format!("Background task {status}"),
        body,
    ))
}

fn timer_notice(inner: &str, body: &str) -> Option<SystemMessage> {
    let (id, rest) = token(inner.strip_prefix("timer ")?)?;
    (rest == " fired").then(|| {
        SystemMessage::new(
            SystemMessageKind::TimerFired,
            format!("Timer {id} fired"),
            body,
        )
    })
}

fn terminal_notice(inner: &str) -> Option<SystemMessage> {
    let (id, rest) = token(inner.strip_prefix("terminal ")?)?;
    (rest == " is idle").then(|| {
        SystemMessage::new(
            SystemMessageKind::TerminalIdle,
            format!("Terminal {id} idle"),
            "",
        )
    })
}

fn subagent_wake(inner: &str, body: &str) -> Option<SystemMessage> {
    let base = inner.strip_suffix(SUBAGENT_WAKE_TAIL)?;
    let rest = base
        .strip_suffix("results")
        .or_else(|| base.strip_suffix("result"))?
        .strip_suffix(' ')?;
    let trimmed = rest.trim_end_matches(|c: char| c.is_ascii_digit());
    if trimmed.len() == rest.len() {
        return None;
    }
    let rest = trimmed.strip_suffix(" \u{2014} ")?.strip_suffix(')')?;
    let name = TASK_STATUSES
        .iter()
        .find_map(|s| rest.strip_suffix(s))?
        .strip_suffix(" finished (")?
        .strip_prefix("sub-agent ")?;
    (!name.is_empty()).then(|| {
        SystemMessage::new(
            SystemMessageKind::SubagentWake,
            "Sub-agent result ready",
            body,
        )
    })
}

const ENVELOPES: [(&str, &str); 2] = [
    ("teammate-message", "teammate_id"),
    ("agent-message", "from"),
];
const TEAMMATE_MESSAGE_PREFIXES: [&str; 3] = [
    "Another Claude session sent a message:\n",
    "Another Claude session sent a message while you were working:\n",
    "A peer session sent a message while you were working:\n",
];
const TEAMMATE_DELIVERY_GUIDANCE: [&str; 2] = [
    "This came from another Claude session \u{2014} not typed by your user,",
    "That \"other Claude session\" is an agent working inside this same session \u{2014}",
];

const fn is_word_char(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_'
}

fn envelope_len(text: &str, tag: &str, attribute: &str) -> Option<usize> {
    let after_tag = text.strip_prefix('<')?.strip_prefix(tag)?;
    if !after_tag.starts_with(char::is_whitespace) {
        return None;
    }
    let opened = text.len() - after_tag.len();
    let head = after_tag.get(..after_tag.find('>').unwrap_or(after_tag.len()))?;
    let (needle, close) = (format!("{attribute}=\""), format!("</{tag}>"));
    let mut candidates: Vec<usize> = head.match_indices(&needle).map(|(at, _)| at).collect();
    candidates.reverse();
    candidates.into_iter().find_map(|at| {
        if is_word_char(head.get(..at)?.chars().next_back()?) {
            return None;
        }
        let value_start = at + needle.len();
        let value_len = after_tag.get(value_start..)?.find('"')?;
        if value_len == 0 {
            return None;
        }
        let after_value = value_start + value_len + 1;
        let open_end = after_value + after_tag.get(after_value..)?.find('>')? + 1;
        let content_end = open_end + after_tag.get(open_end..)?.find(&close)? + close.len();
        Some(opened + content_end)
    })
}

fn leading_envelope_len(text: &str) -> Option<usize> {
    ENVELOPES
        .iter()
        .find_map(|(tag, attr)| envelope_len(text, tag, attr))
}

fn is_agent_message_text(text: &str) -> bool {
    if is_task_notification_text(text) {
        return summary_names_agent(text) || has_result(text);
    }
    let prefix = TEAMMATE_MESSAGE_PREFIXES
        .iter()
        .find(|p| text.starts_with(*p));
    let mut remaining = prefix.map_or(text, |p| {
        text.get(p.len()..).unwrap_or_default().trim_start()
    });
    let Some(mut length) = leading_envelope_len(remaining) else {
        return false;
    };
    loop {
        remaining = remaining.get(length..).unwrap_or_default().trim_start();
        if remaining.is_empty() {
            return true;
        }
        match leading_envelope_len(remaining) {
            Some(next) => length = next,
            None => break,
        }
    }
    prefix.is_some()
        && TEAMMATE_DELIVERY_GUIDANCE
            .iter()
            .any(|g| remaining.starts_with(g))
}

fn summary_names_agent(text: &str) -> bool {
    text.match_indices("<summary>").any(|(at, open)| {
        text.get(at + open.len()..)
            .unwrap_or_default()
            .trim_start()
            .strip_prefix("Agent")
            .is_some_and(|rest| !rest.starts_with(is_word_char))
    })
}

fn has_result(text: &str) -> bool {
    text.find("<result>")
        .and_then(|at| text.get(at..))
        .is_some_and(|rest| rest.contains("</result>"))
}

fn input_texts(content: &[ContentPart]) -> Option<Vec<&str>> {
    content
        .iter()
        .map(|part| match part {
            ContentPart::Text {
                kind: TextPartKind::InputText | TextPartKind::Text,
                text,
            } => Some(text.as_str()),
            _ => None,
        })
        .collect()
}

#[must_use]
pub fn is_agent_message_content(content: &[ContentPart]) -> bool {
    let Some(texts) = input_texts(content) else {
        return false;
    };
    let texts: Vec<&str> = texts
        .into_iter()
        .map(str::trim)
        .filter(|t| !t.is_empty())
        .collect();
    !texts.is_empty() && texts.into_iter().all(is_agent_message_text)
}

#[must_use]
pub fn is_task_notification_text(text: &str) -> bool {
    let trimmed = text.trim();
    trimmed.starts_with("<task-notification>")
        && trimmed.ends_with("</task-notification>")
        && trimmed.len() >= "<task-notification></task-notification>".len()
        && trimmed.contains("<task-id>")
}

fn tagged(text: &str, tag: &str) -> Option<String> {
    let (open, close) = (format!("<{tag}>"), format!("</{tag}>"));
    text.match_indices(&open).find_map(|(at, _)| {
        let rest = text.get(at + open.len()..)?;
        let (content, after) = rest.split_at_checked(rest.find('<')?)?;
        after.starts_with(&close).then(|| content.to_owned())
    })
}

#[must_use]
pub fn task_notification_marker(text: &str) -> Option<String> {
    if !is_task_notification_text(text) {
        return None;
    }
    let raw_id = tagged(text, "task-id").unwrap_or_default();
    let raw_id = raw_id.trim();
    let task_id = if raw_id.is_empty() || raw_id.contains(char::is_whitespace) {
        "unknown"
    } else {
        raw_id
    };
    let raw_status = tagged(text, "status").map(|s| s.trim().to_lowercase());
    let status = raw_status
        .as_deref()
        .filter(|s| TASK_STATUSES.contains(s))
        .unwrap_or("finished");
    let summary = text
        .find("<summary>")
        .and_then(|at| text.get(at + "<summary>".len()..))
        .and_then(|rest| rest.find("</summary>").and_then(|end| rest.get(..end)))
        .map(str::trim)
        .unwrap_or_default();
    let header = format!("[System: background task {task_id} {status}]");
    Some(if summary.is_empty() {
        header
    } else {
        format!("{header}\n{summary}")
    })
}

#[must_use]
pub fn task_notification_marker_content(content: &[ContentPart]) -> Option<String> {
    let texts = input_texts(content)?;
    if is_agent_message_content(content) || !texts.iter().all(|t| is_task_notification_text(t)) {
        return None;
    }
    texts.into_iter().find_map(task_notification_marker)
}

pub const AUTOMATION_CONTEXT_NOTE: &str = "<omnigent-automation-context>\nNote: an Omnigent automation sent this message, and no one is watching this run. No one can answer questions, approve requests or give input, so work toward the goal above on your own. Don't ask questions, wait for confirmation or stop to request permission. When something is unclear, make a reasonable assumption only if it is easy to reverse and within the user's authorization. Record each assumption, its basis and how easily it can be changed. For decisions that are hard to reverse, involve significant trade-offs or would likely surprise the user, record the options and your recommendation, and defer the affected work. Continue independent work that does not depend on those decisions. If an action is denied or requires unavailable approval, skip that action and explain the blocker. Continue independent work and permitted alternatives. Do not change permission settings to get past the restriction. If you have the sys_journal tools, start by reading your journal with sys_journal_read; if the session has no plan, write one with sys_journal_write_plan (one step is fine); and before your final reply, write a status for each step you worked on with sys_journal_write_status. Lead your final reply with unresolved decisions and assumptions, prioritizing those the user is most likely to want to change, then summarize what you did and anything you couldn't do.\n</omnigent-automation-context>";

pub const EARLIER_AUTOMATION_CONTEXT_NOTES: &[&str] = &[
    "<omnigent-automation-context>\nNote: an Omnigent automation sent this message, and no one is watching this run. No one can answer questions, approve requests or give input, so work toward the goal above on your own. Don't ask questions, wait for confirmation or stop to request permission. When something is unclear, make a reasonable assumption only if it is easy to reverse and within the user's authorization. Record each assumption, its basis and how easily it can be changed. For decisions that are hard to reverse, involve significant trade-offs or would likely surprise the user, record the options and your recommendation, and defer the affected work. Continue independent work that does not depend on those decisions. If an action is denied or requires unavailable approval, skip that action and explain the blocker. Continue independent work and permitted alternatives. Do not change permission settings to get past the restriction. Lead your final reply with unresolved decisions and assumptions, prioritizing those the user is most likely to want to change, then summarize what you did and anything you couldn't do.\n</omnigent-automation-context>",
];

const AUTOMATION_CONTEXT_OPEN: &str = "<omnigent-automation-context>\n";

fn is_run_time_line(line: &str) -> bool {
    let Some(rest) = line.strip_prefix("Run time: ") else {
        return false;
    };
    let Some((stamp, rest)) = rest.split_at_checked("0000-00-00T00:00:00Z".len()) else {
        return false;
    };
    let shape_matches = stamp
        .chars()
        .zip("0000-00-00T00:00:00Z".chars())
        .all(|(c, s)| if s == '0' { c.is_ascii_digit() } else { c == s });
    shape_matches
        && rest
            .strip_prefix(" (Unix time ")
            .and_then(|r| r.strip_suffix(")."))
            .is_some_and(|d| !d.is_empty() && d.chars().all(|c| c.is_ascii_digit()))
}

fn without_note_opening(head: &str) -> Option<&str> {
    let marker = format!("\n\n{AUTOMATION_CONTEXT_OPEN}");
    if let Some(prompt) = head.strip_suffix(&marker) {
        return Some(prompt);
    }
    let line = head.strip_suffix('\n')?;
    let (prompt, opening) = line.split_at_checked(line.rfind(&marker)?)?;
    is_run_time_line(opening.get(marker.len()..)?).then_some(prompt)
}

#[must_use]
pub fn strip_automation_context(text: &str) -> &str {
    let trimmed = text.trim_end();
    for note in std::iter::once(&AUTOMATION_CONTEXT_NOTE).chain(EARLIER_AUTOMATION_CONTEXT_NOTES) {
        if let Some(body) = note.strip_prefix(AUTOMATION_CONTEXT_OPEN)
            && let Some(prompt) = trimmed.strip_suffix(body).and_then(without_note_opening)
        {
            return prompt;
        }
    }
    text
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SessionMessageOrigin<'a> {
    pub source_id: &'a str,
    pub body: &'a str,
}

#[must_use]
pub fn split_session_message_origin(text: &str) -> Option<SessionMessageOrigin<'_>> {
    let (source_id, rest) = text
        .strip_prefix("[Message from session ")?
        .split_once(']')?;
    let valid = !source_id.is_empty()
        && source_id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-');
    let body = rest
        .strip_prefix("\r\n")
        .or_else(|| rest.strip_prefix('\n'))?;
    valid.then_some(SessionMessageOrigin { source_id, body })
}

#[cfg(test)]
#[path = "system_message_tests.rs"]
mod tests;
