//! The Agents panel's spawn tree (web `SubagentsPanel`, `useChildSessions`).

use std::collections::HashSet;

use omnigent_protocol::items::ItemData;
use omnigent_protocol::sessions::{SessionSnapshot, SessionStatus};
use serde_json::{Map, Value};

use super::json::{as_object, opt_object, opt_str, opt_str_non_empty, opt_u64, req_array};
use super::requests::{malformed, validate_identifier};
use super::session_tools::is_side_chat;
use super::{ClientCore, SessionError, lock};
use crate::config::session::{canonical_harness, harness_label};
use crate::http::HttpTransport;
use crate::macros::{enum_table, pub_enums, pub_structs};

/// Levels of sub-agents below the root that are read and shown.
pub const AGENT_TREE_DEPTH: u32 = 3;
const MAX_PARENT_HOPS: usize = 8;
const MAX_LISTS: usize = 64;
const PREVIEW_ITEMS: u32 = 20;
const PREVIEW_CHARS: usize = 150;
pub(crate) const WRAPPER_LABEL: &str = "omnigent.wrapper";
const NATIVE_SUBAGENT_WRAPPERS: [&str; 4] = [
    "codex-native-ui-subagent",
    "opencode-native-ui-subagent",
    "antigravity-native-ui-subagent",
    "claude-code-native-ui-subagent",
];
const ROLE_LABELS: [(&str, &str); 2] = [
    (
        "codex-native-ui-subagent",
        "omnigent.codex_native.agent_role",
    ),
    (
        "antigravity-native-ui-subagent",
        "omnigent.antigravity_native.agent_role",
    ),
];
const RUNNER_DISCONNECT_CODES: [&str; 3] = [
    "runner_disconnected",
    "runner_failed_to_start",
    "runner_process_crash",
];
const USER_ADDED_PREFIX: &str = "ui:";

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AgentActivity => "Where an agent stands (web `AgentActivity`)." {
        Launching => "Starting up.",
        Working => "Working on a task.",
        NeedsYou => "Blocked on an approval or a question.",
        Done => "The latest task completed.",
        Failed => "The latest task failed.",
        Disconnected => "The runner went away; the task did not fail.",
        Idle => "No task has run, or it is waiting for one.",
        Other => "Another task status, shown as reported.",
    }
}

impl AgentActivity {
    /// Finished or idle: the panel dims these so live agents stand out.
    #[must_use]
    pub const fn is_settled(self) -> bool {
        matches!(self, Self::Done | Self::Idle)
    }
}

enum_table! {
    impl AgentActivity;
    /// The stable machine value, as a child section's `state` detail carries it.
    #[must_use] pub const fn key;
    {
        Launching => "launching", Working => "working", NeedsYou => "needs_you",
        Done => "done", Failed => "failed", Disconnected => "disconnected",
        Idle => "idle", Other => "other",
    }
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AgentRole => "What a sub-agent does, by its type, for its icon (web `iconForAgentType`)." {
        Explore => "Explores a codebase.",
        Research => "Researches.",
        Plan => "Plans or designs.",
        Review => "Reviews.",
        Test => "Tests.",
        Docs => "Writes documents.",
        Code => "Writes code.",
        Generic => "Anything else.",
    }
}

impl AgentRole {
    /// The role of an agent type such as `Explore` or `researcher`.
    #[must_use]
    pub fn of(agent_type: Option<&str>) -> Self {
        let kind = agent_type.unwrap_or_default().to_lowercase();
        let has = |part: &str| kind.contains(part);
        if has("explore") {
            Self::Explore
        } else if has("research") {
            Self::Research
        } else if has("plan") || has("architect") {
            Self::Plan
        } else if has("review") {
            Self::Review
        } else if has("test") {
            Self::Test
        } else if has("doc") || has("writ") {
            Self::Docs
        } else if ["code", "eng", "dev", "front", "back"]
            .iter()
            .any(|part| has(part))
        {
            Self::Code
        } else {
            Self::Generic
        }
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AgentStatus => "An agent's status: its activity, the word for it and, for failures, the first error line." {
        pub activity: AgentActivity => "Where it stands.",
        pub label: String => "\"Working\", \"Needs you\", or a task status as reported.",
        pub detail: Option<String> => "The first line of the error behind a failure or disconnect.",
    }
}

impl AgentStatus {
    fn new(activity: AgentActivity, label: &str) -> Self {
        Self {
            activity,
            label: label.to_owned(),
            detail: None,
        }
    }

    fn with_error(activity: AgentActivity, label: &str, message: &str) -> Self {
        Self {
            detail: first_line(message),
            ..Self::new(activity, label)
        }
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct ChildSessionRow => "One `ChildSessionSummary` row of `GET /v1/sessions/{id}/child_sessions`." {
        pub id: String => "The child session.",
        pub title: Option<String> => "`{tool}:{session_name}`.",
        pub task_summary: Option<String> => "A label derived from its task.",
        pub tool: Option<String> => "The sub-agent type.",
        pub session_name: Option<String> => "The instance name.",
        pub labels: Map<String, Value> => "The child's labels.",
        pub current_task_status: Option<String> => "The latest task's status.",
        pub last_task_error: Option<(String, String)> => "The latest failed run's `(code, message)`.",
        pub busy: bool => "A task is queued or running.",
        pub last_message_preview: Option<String> => "Its latest message, one line.",
        pub pending_elicitations_count: u64 => "Requests it waits on.",
        pub routed_model: Option<String> => "The model smart routing picked for it.",
    }
}

impl ChildSessionRow {
    fn label(&self, key: &str) -> Option<&str> {
        self.labels.get(key).and_then(Value::as_str)
    }

    /// Where the child stands (web `childStatus`).
    #[must_use]
    pub fn status(&self) -> AgentStatus {
        use AgentActivity as A;
        if self.pending_elicitations_count > 0 {
            return AgentStatus::new(A::NeedsYou, "Needs you");
        }
        let task = self
            .current_task_status
            .as_deref()
            .filter(|s| !s.is_empty());
        if task == Some("launching") {
            return AgentStatus::new(A::Launching, "Launching");
        }
        if self.busy {
            return AgentStatus::new(A::Working, "Working");
        }
        if let Some((code, message)) = &self.last_task_error {
            return if RUNNER_DISCONNECT_CODES.contains(&code.as_str()) {
                AgentStatus::with_error(A::Disconnected, "Disconnected", message)
            } else {
                AgentStatus::with_error(A::Failed, "Failed", message)
            };
        }
        match task {
            Some("failed") => AgentStatus::new(A::Failed, "Failed"),
            Some("completed") => AgentStatus::new(A::Done, "Done"),
            Some(other) => AgentStatus::new(A::Other, other),
            None => AgentStatus::new(A::Idle, "Idle"),
        }
    }

    /// The row's name (web `childPrimaryLabel`): a native sub-agent's type, else its task, its instance name or its title's name part.
    #[must_use]
    pub fn display_name(&self) -> String {
        child_display_name(
            &self.id,
            self.title.as_deref(),
            self.tool.as_deref(),
            self.task_summary.as_deref(),
            self.session_name.as_deref(),
            self.label(WRAPPER_LABEL),
        )
        .to_owned()
    }

    /// The role behind its icon: a native child's role label, else its type.
    #[must_use]
    pub fn role(&self) -> AgentRole {
        let wrapper = self.label(WRAPPER_LABEL);
        let role_label = ROLE_LABELS
            .iter()
            .find(|(owner, _)| Some(*owner) == wrapper)
            .and_then(|(_, key)| self.label(key));
        AgentRole::of(role_label.or(self.tool.as_deref()))
    }

    /// Whether it is a side chat (Codex's `/side` fork), listed among the sub-agents.
    #[must_use]
    pub fn is_side_chat(&self) -> bool {
        is_side_chat(|key| self.label(key))
    }
}

pub(crate) fn child_display_name<'a>(
    id: &'a str,
    title: Option<&'a str>,
    tool: Option<&'a str>,
    task: Option<&'a str>,
    name: Option<&'a str>,
    wrapper: Option<&str>,
) -> &'a str {
    let present = |value: &&str| !value.is_empty();
    let title = title.filter(present);
    let tool = tool.filter(present);
    if wrapper.is_some_and(|value| NATIVE_SUBAGENT_WRAPPERS.contains(&value))
        && !title.is_some_and(|value| value.starts_with(USER_ADDED_PREFIX))
    {
        return tool.or(title).unwrap_or(id);
    }
    let title_name = title
        .and_then(|value| value.split_once(':'))
        .map(|(_, name)| name);
    task.filter(present)
        .or_else(|| name.filter(present))
        .or_else(|| title_name.filter(present))
        .or(title)
        .or(tool)
        .unwrap_or(id)
}

fn wrapper_harness(wrapper: &str) -> Option<&str> {
    let full = wrapper.strip_suffix("-subagent").unwrap_or(wrapper);
    let harness = full.strip_suffix("-ui")?;
    harness.ends_with("-native").then_some(match harness {
        "claude-code-native" => "claude-native",
        other => other,
    })
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AgentNode => "One agent in the tree." {
        pub session_id: String => "Its session.",
        pub parent_id: Option<String> => "The agent it runs under; `None` for the root.",
        pub depth: u32 => "Levels below the root: 0 for the root.",
        pub name: String => "Its name.",
        pub role: AgentRole => "What it does, for its icon.",
        pub harness: Option<String> => "The harness identified by the session or its native wrapper.",
        pub status: AgentStatus => "Where it stands.",
        pub preview: Option<String> => "Its latest message, one line.",
        pub routed_model: Option<String> => "The model smart routing picked for it.",
        pub child_count: u32 => "Sub-agents listed under it.",
        pub is_side_chat: bool => "A side chat rather than a sub-agent; never the root.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AgentTree => "The spawn tree: the root first, then each agent followed by its own sub-agents." {
        pub root_id: String => "The top-level session.",
        pub nodes: Vec<AgentNode> => "Every agent, depth first.",
    }
}

impl AgentTree {
    /// Agents below the root.
    #[must_use]
    pub const fn subagent_count(&self) -> usize {
        self.nodes.len().saturating_sub(1)
    }
}

/// Decodes a `child_sessions` response.
/// # Errors
/// A description when the body is not a list of child sessions.
pub fn decode_child_sessions(value: &Value) -> Result<Vec<ChildSessionRow>, String> {
    req_array(as_object(value, "child sessions response")?, "data")?
        .iter()
        .map(decode_child)
        .collect()
}

fn decode_child(value: &Value) -> Result<ChildSessionRow, String> {
    let row = as_object(value, "child session")?;
    let id = opt_str_non_empty(row, "id")?.ok_or("`id` is missing")?;
    let last_task_error = opt_object(row, "last_task_error")?.and_then(|error| {
        let text = |key: &str| error.get(key).and_then(Value::as_str).unwrap_or_default();
        let (code, message) = (text("code"), text("message"));
        (!code.is_empty() && !message.is_empty()).then(|| (code.to_owned(), message.to_owned()))
    });
    Ok(ChildSessionRow {
        title: opt_str(row, "title")?,
        task_summary: opt_str(row, "task_summary")?,
        tool: opt_str(row, "tool")?,
        session_name: opt_str(row, "session_name")?,
        labels: opt_object(row, "labels")?.cloned().unwrap_or_default(),
        current_task_status: opt_str(row, "current_task_status")?,
        last_task_error,
        busy: row.get("busy").and_then(Value::as_bool).unwrap_or_default(),
        last_message_preview: opt_str_non_empty(row, "last_message_preview")?,
        pending_elicitations_count: opt_u64(row, "pending_elicitations_count")?.unwrap_or_default(),
        routed_model: opt_str_non_empty(row, "routed_model")?,
        id,
    })
}

/// The root's status from its snapshot (web `sessionStatus`).
#[must_use]
pub fn root_status(snapshot: &SessionSnapshot) -> AgentStatus {
    use AgentActivity as A;
    match &snapshot.status {
        SessionStatus::Launching => AgentStatus::new(A::Launching, "Launching"),
        SessionStatus::Running => AgentStatus::new(A::Working, "Working"),
        SessionStatus::Failed => {
            let error = snapshot.last_task_error.value();
            let field = |key: &str| error.and_then(|error| error.get(key)).map(String::as_str);
            let message = field("message").unwrap_or_default();
            if field("code").is_some_and(|code| RUNNER_DISCONNECT_CODES.contains(&code)) {
                AgentStatus::with_error(A::Disconnected, "Disconnected", message)
            } else {
                AgentStatus::new(A::Failed, "Failed")
            }
        }
        _ => AgentStatus::new(A::Idle, "Idle"),
    }
}

/// The root's name: a native harness's product name, else its agent's name, else "main".
#[must_use]
pub fn root_name(snapshot: &SessionSnapshot) -> String {
    let harness = snapshot.harness.value().map(String::as_str);
    if canonical_harness(harness).ends_with("-native") {
        return harness_label(harness);
    }
    snapshot
        .agent_name
        .value()
        .filter(|name| !name.is_empty())
        .cloned()
        .unwrap_or_else(|| "main".to_owned())
}

fn first_line(message: &str) -> Option<String> {
    message
        .lines()
        .map(str::trim)
        .find(|line| !line.is_empty())
        .map(str::to_owned)
}

fn preview(text: &str) -> Option<String> {
    let text = text.trim();
    if text.is_empty() {
        return None;
    }
    let mut preview: String = text.chars().take(PREVIEW_CHARS).collect();
    if text.chars().nth(PREVIEW_CHARS).is_some() {
        preview.push('\u{2026}');
    }
    Some(preview)
}

impl<T: HttpTransport> ClientCore<T> {
    /// The spawn tree `session_id` belongs to, from its root.
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; the read errors; [`SessionError::MalformedResponse`] for an unreadable child list.
    pub async fn agent_tree(&self, session_id: &str) -> Result<AgentTree, SessionError> {
        dispatched!(self, {
            let root = self.root_snapshot(session_id).await?;
            let mut seen = HashSet::from([root.id.clone()]);
            let mut top = self.child_sessions(&root.id, &mut seen).await?;
            let mut nodes = vec![AgentNode {
                session_id: root.id.clone(),
                parent_id: None,
                depth: 0,
                name: root_name(&root),
                harness: root
                    .labels
                    .value()
                    .and_then(|labels| labels.get(WRAPPER_LABEL))
                    .and_then(|wrapper| wrapper_harness(wrapper))
                    .map(str::to_owned)
                    .or_else(|| root.harness.value().map(|id| canonical_harness(Some(id)))),
                role: AgentRole::Generic,
                status: root_status(&root),
                preview: self.latest_message(&root.id).await?,
                routed_model: None,
                child_count: u32::try_from(top.len()).unwrap_or(u32::MAX),
                is_side_chat: false,
            }];
            let mut lists = 1;
            // Depth first: `levels` holds the unvisited rows of each open level, reversed.
            top.reverse();
            let mut levels = vec![top];
            let mut parents = vec![root.id.clone()];
            while let Some(level) = levels.last_mut() {
                let Some(child) = level.pop() else {
                    levels.pop();
                    parents.pop();
                    continue;
                };
                let depth = u32::try_from(levels.len()).unwrap_or(u32::MAX);
                let mut grandchildren = Vec::new();
                if depth < AGENT_TREE_DEPTH && lists < MAX_LISTS {
                    grandchildren = self.child_sessions(&child.id, &mut seen).await?;
                    lists += 1;
                }
                nodes.push(AgentNode {
                    parent_id: parents.last().cloned(),
                    depth,
                    name: child.display_name(),
                    role: child.role(),
                    harness: child
                        .label(WRAPPER_LABEL)
                        .and_then(wrapper_harness)
                        .or_else(|| (child.tool.as_deref() == Some("pi")).then_some("pi-native"))
                        .map(str::to_owned),
                    status: child.status(),
                    preview: child.last_message_preview.clone(),
                    routed_model: child.routed_model.clone(),
                    child_count: u32::try_from(grandchildren.len()).unwrap_or(u32::MAX),
                    is_side_chat: child.is_side_chat(),
                    session_id: child.id.clone(),
                });
                if !grandchildren.is_empty() {
                    grandchildren.reverse();
                    levels.push(grandchildren);
                    parents.push(child.id);
                }
            }
            Ok(AgentTree {
                root_id: root.id,
                nodes,
            })
        })
    }

    async fn root_snapshot(&self, session_id: &str) -> Result<SessionSnapshot, SessionError> {
        let mut snapshot = self.fetch_snapshot(session_id).await?.0.snapshot;
        if let Some(root) = snapshot
            .root_conversation_id
            .value()
            .filter(|root| !root.is_empty())
            .cloned()
        {
            if root != snapshot.id {
                snapshot = self.fetch_snapshot(&root).await?.0.snapshot;
            }
            return Ok(snapshot);
        }
        for _ in 0..MAX_PARENT_HOPS {
            let Some(parent) = snapshot
                .parent_session_id
                .value()
                .filter(|parent| !parent.is_empty() && **parent != snapshot.id)
                .cloned()
            else {
                break;
            };
            snapshot = self.fetch_snapshot(&parent).await?.0.snapshot;
        }
        Ok(snapshot)
    }

    async fn child_sessions(
        &self,
        session_id: &str,
        seen: &mut HashSet<String>,
    ) -> Result<Vec<ChildSessionRow>, SessionError> {
        validate_identifier(session_id)?;
        let path = format!("/v1/sessions/{session_id}/child_sessions");
        let value = self.get_json(&path, &[]).await?;
        let mut rows = decode_child_sessions(&value).map_err(malformed(&path))?;
        // Children run on this session's runner: their requests are keyed by its host.
        // Only the first edge to a session belongs in the tree and its routing table.
        rows.retain(|row| seen.insert(row.id.clone()));
        let mut state = lock(&self.state);
        for row in &rows {
            state.routing.record_parent(&row.id, session_id);
        }
        drop(state);
        Ok(rows)
    }

    async fn latest_message(&self, session_id: &str) -> Result<Option<String>, SessionError> {
        let page = self.history_page(session_id, None, PREVIEW_ITEMS).await?;
        Ok(page.items.iter().rev().find_map(|item| match &item.data {
            ItemData::Message(message) if !message.is_hidden_context() => {
                preview(&message.visible_text())
            }
            _ => None,
        }))
    }
}

#[cfg(test)]
#[path = "agent_tree_tests.rs"]
mod tests;
