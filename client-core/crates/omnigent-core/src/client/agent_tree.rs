//! The Agents panel's spawn tree (web `SubagentsPanel`, `useChildSessions`).

use std::collections::HashSet;

use omnigent_protocol::items::ItemData;
use omnigent_protocol::sessions::{SessionSnapshot, SessionStatus};
use serde_json::{Map, Value};

use super::json::Obj;
use super::requests::{malformed, session_path};
use super::session_tools::is_side_chat;
use super::{ClientCore, SessionError, lock};
use crate::config::session::{canonical_harness, harness_label};
use crate::http::HttpTransport;
use crate::macros::{enum_table, pub_structs};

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

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AgentActivity => "Agent execution state." {
        Launching, Working, NeedsYou, Done, Failed, Disconnected, Idle, Other,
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

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AgentRole => "Sub-agent role category." {
        Explore, Research, Plan, Review, Test, Docs, Code, Generic,
    }
}

impl AgentRole {
    /// The role of an agent type such as `Explore` or `researcher`.
    #[must_use]
    pub fn of(agent_type: Option<&str>) -> Self {
        const RULES: [(&[&str], AgentRole); 7] = [
            (&["explore"], AgentRole::Explore),
            (&["research"], AgentRole::Research),
            (&["plan", "architect"], AgentRole::Plan),
            (&["review"], AgentRole::Review),
            (&["test"], AgentRole::Test),
            (&["doc", "writ"], AgentRole::Docs),
            (&["code", "eng", "dev", "front", "back"], AgentRole::Code),
        ];
        let kind = agent_type.unwrap_or_default().to_lowercase();
        RULES
            .iter()
            .find_map(|(needles, role)| needles.iter().any(|n| kind.contains(n)).then_some(*role))
            .unwrap_or(Self::Generic)
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AgentStatus => "An agent's status and optional failure detail." {
        pub activity: AgentActivity, pub label: String, pub detail: Option<String>,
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
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct ChildSessionRow => "One row of `GET /v1/sessions/{id}/child_sessions`." {
        pub id: String, pub title: Option<String>, pub task_summary: Option<String>,
        pub tool: Option<String>, pub session_name: Option<String>, pub labels: Map<String, Value>,
        pub current_task_status: Option<String>, pub last_task_error: Option<(String, String)>,
        pub busy: bool, pub last_message_preview: Option<String>,
        pub pending_elicitations_count: u64, pub routed_model: Option<String>,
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
        pub session_id: String, pub parent_id: Option<String>, pub depth: u32, pub name: String,
        pub role: AgentRole, pub harness: Option<String>, pub status: AgentStatus,
        pub preview: Option<String>, pub routed_model: Option<String>,
        pub child_count: u32, pub is_side_chat: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AgentTree => "The spawn tree, depth first from its root." {
        pub root_id: String, pub nodes: Vec<AgentNode>,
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
pub fn decode_child_sessions(value: &Value) -> Result<Vec<ChildSessionRow>, String> {
    Obj::of(value, "child sessions response")?.req_list("data", decode_child)
}

fn decode_child(value: &Value) -> Result<ChildSessionRow, String> {
    let row = Obj::of(value, "child session")?;
    let id = row.non_empty("id")?.ok_or("`id` is missing")?;
    let last_task_error = row.obj("last_task_error")?.and_then(|error| {
        let text = |key: &str| error.get(key).and_then(Value::as_str).unwrap_or_default();
        let (code, message) = (text("code"), text("message"));
        (!code.is_empty() && !message.is_empty()).then(|| (code.to_owned(), message.to_owned()))
    });
    decode_obj! { row => ChildSessionRow {
        title: str, task_summary: str, tool: str, session_name: str,
        labels = row.obj("labels")?.map(|m| m.0.clone()).unwrap_or_default(),
        current_task_status: str, = last_task_error,
        busy = row.get("busy").and_then(Value::as_bool).unwrap_or_default(),
        last_message_preview: non_empty, pending_elicitations_count: u64,
        routed_model: non_empty, = id,
    }}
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
        let path = session_path(session_id, "/child_sessions")?;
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
