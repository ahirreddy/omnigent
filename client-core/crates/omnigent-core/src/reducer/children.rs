//! Sub-agent (child session) sections for the parent's composer tally and Agents tab.

use serde_json::{Map, Value};

use super::presentation::{EventSection, SUMMARY_CHARS, bounded};
use super::state::DetailSection;
use crate::agent_tree::{AgentStatus, ChildSessionRow, WRAPPER_LABEL, child_display_name};
use crate::macros::{build, fmt, lut, methods};
use crate::session_tools::is_side_chat;

const SIDE_CHAT_KIND: &str = "side_chat";

fn string<'a>(fields: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    fields.get(key).and_then(Value::as_str)
}
fn label<'a>(fields: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    fields
        .get("labels")
        .and_then(Value::as_object)
        .and_then(|l| l.get(key))
        .and_then(Value::as_str)
}
fn error_message(fields: &Map<String, Value>) -> Option<&str> {
    lut! { fields.get("last_task_error")?;
        Value::Object(e) => e.get("message").and_then(Value::as_str).or_else(|| e.get("code").and_then(Value::as_str));
        Value::String(m) => Some(m); _ => None;
    }
}
pub(super) fn ordered<'a>(
    children: impl IntoIterator<Item = (&'a String, &'a Map<String, Value>)>,
) -> Vec<(&'a String, &'a Map<String, Value>)> {
    let mut children: Vec<_> = children.into_iter().collect();
    children.sort_by_key(|(id, f)| {
        (
            f.get("created_at")
                .and_then(Value::as_i64)
                .unwrap_or(i64::MAX),
            (*id).clone(),
        )
    });
    children
}

methods! {
    #[must_use] fn child_status(id: &str, fields: &Map<String, Value>) -> AgentStatus {
        build! { ChildSessionRow {
            id: id.to_owned(), current_task_status: string(fields, "current_task_status").map(str::to_owned),
            last_task_error: task_error(fields), busy: fields.get("busy").and_then(Value::as_bool) == Some(true),
            pending_elicitations_count: pending_count(fields), ..ChildSessionRow::default()
        } }.status()
    }
    #[must_use] pub(super) fn child_section(id: &str, fields: &Map<String, Value>) -> EventSection {
        let status = child_status(id, fields);
        let title = string(fields, "title").or_else(|| string(fields, "session_name")).or_else(|| string(fields, "agent_name")).unwrap_or("Subagent");
        let mut details = vec![DetailSection::new("state", "State", status.activity.key(), false)];
        let mut add = |key: &str, label: &str, value: Option<&str>| {
            if let Some(v) = value.map(str::trim).filter(|v| !v.is_empty()) {
                details.push(DetailSection::new(key, label, bounded(v, SUMMARY_CHARS), false));
            }
        };
        let agent = string(fields, "tool").or_else(|| string(fields, "agent_name"));
        let name = child_display_name(id, string(fields, "title"), agent, string(fields, "task_summary"), string(fields, "session_name"), label(fields, WRAPPER_LABEL));
        add("child-name", "Name", Some(name));
        add("goal", "Goal", string(fields, "task_summary"));
        add("activity", "Latest", string(fields, "last_message_preview"));
        add("agent", "Agent", agent);
        add("error", "Error", error_message(fields));
        let pending = pending_count(fields);
        add("pending", "Pending requests", (pending > 0).then(|| pending.to_string()).as_deref());
        add("started", "Started", fields.get("created_at").and_then(Value::as_i64).map(|s| s.to_string()).as_deref());
        details.push(DetailSection::new("id", "Session ID", id, false));
        if is_side_chat(|k| label(fields, k)) { details.push(DetailSection::new("kind", "Kind", SIDE_CHAT_KIND, false)); }
        let mut section = EventSection::new(&fmt! { "child-{id}" }, title, status.label);
        (section.details, section.session_id) = (details, Some(id.to_owned()));
        section
    }
    fn pending_count(fields: &Map<String, Value>) -> u64 { fields.get("pending_elicitations_count").and_then(Value::as_u64).unwrap_or(0) }
    fn task_error(fields: &Map<String, Value>) -> Option<(String, String)> {
        let message = error_message(fields)?;
        let code = lut! { fields.get("last_task_error"); Some(Value::Object(e)) => e.get("code").and_then(Value::as_str); _ => None; };
        Some((code.unwrap_or_default().to_owned(), message.to_owned()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        agent_tree::AgentActivity,
        testing::{eqs, for_cases},
    };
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
    fn classification_errors_ordering_and_sections() {
        use AgentActivity as A;
        let err_fields = fields(r#"{"last_task_error":"boom"}"#);
        let (st, num, cancelled) = (
            child_status("conv_c", &err_fields),
            fields(r#"{"last_task_error":5}"#),
            child_status("c", &fields(r#"{"current_task_status":"cancelled"}"#)),
        );
        for_cases! { (raw, want) in {
            (r#"{"last_task_error":{"code":"required_terminal_exited"}}"#, A::Failed);
            (r#"{"busy":true,"pending_elicitations_count":2}"#, A::NeedsYou);
            (r#"{"busy":false,"current_task_status":"launching"}"#, A::Launching);
            (r#"{"busy":true}"#, A::Working); (r#"{"busy":false,"current_task_status":"completed"}"#, A::Done);
            (r#"{"current_task_status":"failed"}"#, A::Failed);
            (r#"{"busy":true,"last_task_error":{"message":"exit 1"}}"#, A::Working);
            (r#"{"last_task_error":{"code":"runner_disconnected","message":"gone"}}"#, A::Disconnected);
            (r#"{"busy":false,"current_task_status":null}"#, A::Idle); (r#"{"agent_name":"Codex"}"#, A::Idle);
        } { assert_eq!(child_status("conv_c", &fields(raw)).activity, want); }}
        let (id_a, id_b, cid) = ("a".to_owned(), "b".to_owned(), "c".to_owned());
        let (early, late, unk) = (
            fields(r#"{"created_at":10}"#),
            fields(r#"{"created_at":20}"#),
            Map::new(),
        );
        let ord: Vec<_> = ordered([(&id_a, &unk), (&id_b, &late), (&cid, &early)])
            .into_iter()
            .map(|(id, _)| id.as_str())
            .collect();
        let cs = |id, raw| child_section(id, &fields(raw));
        let sec = cs(
            "conv_c1",
            r#"{"title":"researcher:auth","task_summary":"Write tests","tool":"researcher","busy":true,"pending_elicitations_count":1,"last_message_preview":"Running","created_at":1700000000}"#,
        );
        for_cases! { (k, want) in {
            ("state", Some("needs_you")); ("goal", Some("Write tests")); ("child-name", Some("Write tests")); ("activity", Some("Running"));
            ("agent", Some("researcher")); ("pending", Some("1")); ("started", Some("1700000000")); ("id", Some("conv_c1")); ("error", None); ("kind", None);
        } { assert_eq!(detail(&sec, k), want, "{k}"); }}
        let (created, side, wrapped, odd) = (
            cs("conv_c2", r#"{"agent_name":"Codex"}"#),
            cs(
                "conv_s",
                r#"{"tool":"Side chat","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_nickname":"Side chat"}}"#,
            ),
            cs(
                "conv_w",
                r#"{"labels":{"omnigent.codex_native.agent_nickname":"Euclid"}}"#,
            ),
            cs("conv_o", r#"{"labels":["Side chat"]}"#),
        );
        eqs! {
            (st.activity, st.label.as_str(), st.detail.as_deref(), error_message(&err_fields)) => (A::Failed, "Failed", Some("boom"), Some("boom"));
            (error_message(&num), task_error(&num), cancelled.activity, cancelled.label.as_str(), ord) => (None, None, A::Other, "cancelled", vec!["c", "b", "a"]);
            (sec.id.as_str(), sec.title.as_str(), sec.summary.as_str(), sec.session_id.as_deref()) => ("child-conv_c1", "researcher:auth", "Needs you", Some("conv_c1"));
            (created.title.as_str(), created.summary.as_str(), detail(&created, "child-name"), detail(&created, "state"), detail(&created, "goal")) => ("Codex", "Idle", Some("Codex"), Some("idle"), None);
            (detail(&side, "child-name"), detail(&side, "kind"), detail(&wrapped, "kind"), detail(&odd, "kind")) => (Some("Side chat"), Some(SIDE_CHAT_KIND), None, None);
        }
    }
}
