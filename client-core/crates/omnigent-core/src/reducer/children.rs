//! Sub-agent (child session) sections for the parent's composer tally and Agents tab.
//!
//! The parent stream reports each child through `session.created` and
//! `session.child_session.updated`, whose `child` is the server's `ChildSessionSummary`
//! (`title`, `task_summary`, `tool`, `busy`, `current_task_status`, `last_task_error`,
//! `last_message_preview`, `pending_elicitations_count`, `created_at`, ...). The merged fields
//! are classified by [`ChildSessionRow::status`], the web's `childStatus`, so the stream and the
//! Agents tab agree on whether a child is launching, working, waiting on the user, done, failed,
//! disconnected or idle.
//!
//! Each child becomes a `child-<id>` section: the status label is its summary and the details
//! carry stable ids (`state`, `goal`, `activity`, `agent`, `error`, `pending`, `started`, `id`,
//! and `kind` for a side chat).

use serde_json::{Map, Value};

use super::presentation::{EventSection, SUMMARY_CHARS, bounded};
use super::state::DetailSection;
use crate::agent_tree::{AgentStatus, ChildSessionRow, WRAPPER_LABEL, child_display_name};
use crate::session_tools::is_side_chat;

/// The `kind` detail of a child that is a side chat, not a sub-agent.
const SIDE_CHAT_KIND: &str = "side_chat";

/// Where the child stands, from the fields the stream merged for it. A child the stream only
/// announced (`session.created`) has no summary yet and reads idle, as the web's list does.
#[must_use]
fn child_status(id: &str, fields: &Map<String, Value>) -> AgentStatus {
    ChildSessionRow {
        id: id.to_owned(),
        current_task_status: string(fields, "current_task_status").map(str::to_owned),
        last_task_error: task_error(fields),
        busy: fields.get("busy").and_then(Value::as_bool) == Some(true),
        pending_elicitations_count: pending_count(fields),
        ..ChildSessionRow::default()
    }
    .status()
}

/// One `child-<id>` section.
#[must_use]
pub(super) fn child_section(id: &str, fields: &Map<String, Value>) -> EventSection {
    let status = child_status(id, fields);
    let title = string(fields, "title")
        .or_else(|| string(fields, "session_name"))
        .or_else(|| string(fields, "agent_name"))
        .unwrap_or("Subagent");
    let mut details = vec![DetailSection::new(
        "state",
        "State",
        status.activity.key(),
        false,
    )];
    let mut add = |key: &str, label: &str, value: Option<&str>| {
        if let Some(value) = value.map(str::trim).filter(|value| !value.is_empty()) {
            details.push(DetailSection::new(
                key,
                label,
                bounded(value, SUMMARY_CHARS),
                false,
            ));
        }
    };
    let name = child_display_name(
        id,
        string(fields, "title"),
        string(fields, "tool").or_else(|| string(fields, "agent_name")),
        string(fields, "task_summary"),
        string(fields, "session_name"),
        label(fields, WRAPPER_LABEL),
    );
    add("child-name", "Name", Some(name));
    add("goal", "Goal", string(fields, "task_summary"));
    add("activity", "Latest", string(fields, "last_message_preview"));
    add(
        "agent",
        "Agent",
        string(fields, "tool").or_else(|| string(fields, "agent_name")),
    );
    add("error", "Error", error_message(fields));
    let pending = pending_count(fields);
    let pending = (pending > 0).then(|| pending.to_string());
    add("pending", "Pending requests", pending.as_deref());
    let started = fields
        .get("created_at")
        .and_then(Value::as_i64)
        .map(|seconds| seconds.to_string());
    add("started", "Started", started.as_deref());
    details.push(DetailSection::new("id", "Session ID", id, false));
    if is_side_chat(|key| label(fields, key)) {
        details.push(DetailSection::new("kind", "Kind", SIDE_CHAT_KIND, false));
    }
    let mut section = EventSection::new(&format!("child-{id}"), title, status.label);
    section.details = details;
    section.session_id = Some(id.to_owned());
    section
}

/// Children in the order they started (then by id), so the list never reshuffles.
pub(super) fn ordered<'a>(
    children: impl IntoIterator<Item = (&'a String, &'a Map<String, Value>)>,
) -> Vec<(&'a String, &'a Map<String, Value>)> {
    let mut children: Vec<_> = children.into_iter().collect();
    children.sort_by_key(|(id, fields)| {
        (
            fields
                .get("created_at")
                .and_then(Value::as_i64)
                .unwrap_or(i64::MAX),
            (*id).clone(),
        )
    });
    children
}

fn string<'a>(fields: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    fields.get(key).and_then(Value::as_str)
}

/// One of the child's labels, as its summary reports them.
fn label<'a>(fields: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    fields
        .get("labels")
        .and_then(Value::as_object)
        .and_then(|labels| labels.get(key))
        .and_then(Value::as_str)
}

fn pending_count(fields: &Map<String, Value>) -> u64 {
    fields
        .get("pending_elicitations_count")
        .and_then(Value::as_u64)
        .unwrap_or(0)
}

fn error_message(fields: &Map<String, Value>) -> Option<&str> {
    match fields.get("last_task_error")? {
        Value::Object(error) => error
            .get("message")
            .and_then(Value::as_str)
            .or_else(|| error.get("code").and_then(Value::as_str)),
        Value::String(message) => Some(message),
        _ => None,
    }
}

/// The latest failure as `(code, message)`; a bare text error has no code.
fn task_error(fields: &Map<String, Value>) -> Option<(String, String)> {
    let message = error_message(fields)?;
    let code = match fields.get("last_task_error") {
        Some(Value::Object(error)) => error.get("code").and_then(Value::as_str),
        _ => None,
    };
    Some((code.unwrap_or_default().to_owned(), message.to_owned()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent_tree::AgentActivity;

    fn fields(raw: &str) -> Map<String, Value> {
        serde_json::from_str(raw).unwrap()
    }

    fn detail<'a>(s: &'a EventSection, id: &str) -> Option<&'a str> {
        s.details
            .iter()
            .find(|d| d.id == id)
            .map(|d| d.text.as_str())
    }

    #[test]
    fn classification_errors_and_ordering() {
        use AgentActivity as A;

        let f = fields(r#"{"last_task_error":"boom"}"#);
        let st = child_status("conv_c", &f);
        assert_eq!((st.activity, st.label.as_str()), (A::Failed, "Failed"));
        assert_eq!(
            (st.detail.as_deref(), error_message(&f)),
            (Some("boom"), Some("boom"))
        );
        let num = fields(r#"{"last_task_error":5}"#);
        assert_eq!((error_message(&num), task_error(&num)), (None, None));

        for (raw, want) in [
            (
                r#"{"last_task_error":{"code":"required_terminal_exited"}}"#,
                A::Failed,
            ),
            (
                r#"{"busy":true,"pending_elicitations_count":2}"#,
                A::NeedsYou,
            ),
            (
                r#"{"busy":false,"current_task_status":"launching"}"#,
                A::Launching,
            ),
            (r#"{"busy":true}"#, A::Working),
            (
                r#"{"busy":false,"current_task_status":"completed"}"#,
                A::Done,
            ),
            (r#"{"current_task_status":"failed"}"#, A::Failed),
            (
                r#"{"busy":true,"last_task_error":{"message":"exit 1"}}"#,
                A::Working,
            ),
            (
                r#"{"last_task_error":{"code":"runner_disconnected","message":"gone"}}"#,
                A::Disconnected,
            ),
            (r#"{"busy":false,"current_task_status":null}"#, A::Idle),
            (r#"{"agent_name":"Codex"}"#, A::Idle),
        ] {
            assert_eq!(child_status("conv_c", &fields(raw)).activity, want);
        }
        let c = child_status("c", &fields(r#"{"current_task_status":"cancelled"}"#));
        assert_eq!((c.activity, c.label.as_str()), (A::Other, "cancelled"));

        let (a, b, c) = ("a".to_owned(), "b".to_owned(), "c".to_owned());
        let (early, late, unk) = (
            fields(r#"{"created_at":10}"#),
            fields(r#"{"created_at":20}"#),
            Map::new(),
        );
        let ord: Vec<_> = ordered([(&a, &unk), (&b, &late), (&c, &early)])
            .into_iter()
            .map(|(id, _)| id.as_str())
            .collect();
        assert_eq!(ord, ["c", "b", "a"]);
    }

    #[test]
    fn sections_details_and_side_chat_labels() {
        let cs = |id, raw| child_section(id, &fields(raw));
        let sec = cs(
            "conv_c1",
            r#"{"title":"researcher:auth","task_summary":"Write tests","tool":"researcher","busy":true,"pending_elicitations_count":1,"last_message_preview":"Running","created_at":1700000000}"#,
        );
        assert_eq!(
            (sec.id.as_str(), sec.title.as_str()),
            ("child-conv_c1", "researcher:auth")
        );
        assert_eq!(
            (sec.summary.as_str(), sec.session_id.as_deref()),
            ("Needs you", Some("conv_c1"))
        );
        for (k, want) in [
            ("state", Some("needs_you")),
            ("goal", Some("Write tests")),
            ("child-name", Some("Write tests")),
            ("activity", Some("Running")),
            ("agent", Some("researcher")),
            ("pending", Some("1")),
            ("started", Some("1700000000")),
            ("id", Some("conv_c1")),
            ("error", None),
            ("kind", None),
        ] {
            assert_eq!(detail(&sec, k), want, "{k}");
        }

        let created = cs("conv_c2", r#"{"agent_name":"Codex"}"#);
        assert_eq!(
            (created.title.as_str(), created.summary.as_str()),
            ("Codex", "Idle")
        );
        assert_eq!(detail(&created, "child-name"), Some("Codex"));
        assert_eq!(
            (detail(&created, "state"), detail(&created, "goal")),
            (Some("idle"), None)
        );

        let side_raw = r#"{"tool":"Side chat","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_nickname":"Side chat"}}"#;
        let side = cs("conv_s", side_raw);
        assert_eq!(detail(&side, "child-name"), Some("Side chat"));
        assert_eq!(detail(&side, "kind"), Some(SIDE_CHAT_KIND));
        let w = cs(
            "conv_w",
            r#"{"labels":{"omnigent.codex_native.agent_nickname":"Euclid"}}"#,
        );
        let odd = cs("conv_o", r#"{"labels":["Side chat"]}"#);
        assert_eq!((detail(&w, "kind"), detail(&odd, "kind")), (None, None));
    }
}
