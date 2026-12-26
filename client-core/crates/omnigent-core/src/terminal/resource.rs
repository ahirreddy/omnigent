//! The terminal resource object and its list page.

use serde_json::Value;

use crate::attachments::policy::is_identifier;
use crate::macros::{build, choose, fmt, lut, methods, pub_consts, pub_structs, table};

/// Resource ids of the agent's own terminal (the harness pane behind Chat/Terminal), as opposed to user shells.
pub const AGENT_TERMINAL_IDS: [&str; 13] = table! {
    "terminal_tui_main", "terminal_claude_main", "terminal_codex_main", "terminal_opencode_main",
    "terminal_pi_main", "terminal_cursor_main", "terminal_kiro_main", "terminal_goose_main",
    "terminal_qwen_main", "terminal_antigravity_main", "terminal_kimi_main", "terminal_hermes_main",
    "terminal_devin_main"
};
pub_consts! { pub const DIRECT_ATTACH_PREFIX: &str = "ws://127.0.0.1:" => "Prefix every server-advertised loopback attach URL must have."; }
pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct TerminalResource {
        pub id: String, pub session_id: Option<String>, pub terminal_name: String, pub session_key: String,
        pub running: Option<bool>, pub environment: Option<String>, pub direct_attach_url: Option<String>,
        pub is_agent_terminal: bool, pub display_label: String,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct TerminalPage { pub terminals: Vec<TerminalResource>, pub last_id: Option<String>, pub has_more: bool }
}

impl TerminalResource {
    methods! {
        pub fn decode(value: Value) -> Result<Self, String> => "Decodes one resource object.\n# Errors\nA description when the value is not an object, has no identifier `id`, or has a `type` other than `terminal`." {
            let Value::Object(raw) = value else { return Err("terminal resource is not a JSON object".to_owned()); };
            let id = lut! { raw.get("id"); Some(Value::String(id)) if is_identifier(id) => id.clone(); Some(o) => return Err(fmt! { "terminal resource id is invalid: {o}" }); None => return Err("terminal resource has no id".to_owned()); };
            match raw.get("type") { Some(Value::String(k)) if k == "terminal" => {} None => {} Some(o) => return Err(fmt! { "resource {id} has type {o}, not terminal" }) }
            let metadata = lut! { raw.get("metadata"); None | Some(Value::Null) => None; Some(Value::Object(m)) => Some(m); Some(o) => return Err(fmt! { "resource {id} metadata is not an object: {o}" }); };
            let meta_str = |key: &str| metadata.and_then(|m| m.get(key)).and_then(Value::as_str).filter(|v| !v.is_empty()).map(str::to_owned);
            let name = raw.get("name").and_then(Value::as_str).unwrap_or_default();
            let (name_terminal, name_key) = name.split_once(':').unwrap_or((name, ""));
            let terminal_name = meta_str("terminal_name").unwrap_or_else(|| choose! { name_terminal.is_empty() => id.clone(); name_terminal.to_owned() });
            let session_key = meta_str("session_key").unwrap_or_else(|| name_key.to_owned());
            let running = lut! { metadata.and_then(|m| m.get("running")); None | Some(Value::Null) => None; Some(Value::Bool(b)) => Some(*b); Some(o) => return Err(fmt! { "resource {id} running is not a bool: {o}" }); };
            let direct_attach_url = meta_str("direct_attach_url").filter(|u| u.starts_with(DIRECT_ATTACH_PREFIX));
            let str_field = |k| raw.get(k).and_then(Value::as_str).map(str::to_owned);
            let is_agent_terminal = AGENT_TERMINAL_IDS.contains(&id.as_str());
            let display_label = choose! { session_key.is_empty() => terminal_name.clone(); fmt! { "{terminal_name} · {session_key}" } };
            Ok(build! { Self { session_id: str_field("session_id"), environment: str_field("environment"), id, terminal_name, session_key, running, direct_attach_url, is_agent_terminal, display_label } })
        }
        #[must_use] pub fn is_agent_terminal(&self) -> bool => "Whether this is the agent's own terminal rather than a user shell." { AGENT_TERMINAL_IDS.contains(&self.id.as_str()) }
        #[must_use] pub fn display_label(&self) -> String => "The display label, `bash · s1`, or just the name without a session key." {
            choose! { self.session_key.is_empty() => self.terminal_name.clone(); fmt! { "{} · {}", self.terminal_name, self.session_key } }
        }
    }
}

impl TerminalPage {
    methods! {
        pub fn decode(value: Value) -> Result<Self, String> => "Decodes a `PaginatedList` body.\n# Errors\nA description when the body has no `data` array, or an element is not a terminal resource (non-terminal rows are an error here because this route is typed)." {
            let Value::Object(mut obj) = value else { return Err("terminal list is not a JSON object".to_owned()); };
            let Some(Value::Array(rows)) = obj.remove("data") else { return Err("terminal list has no data array".to_owned()); };
            let terminals = rows.into_iter().enumerate().map(|(i, row)| TerminalResource::decode(row).map_err(|m| fmt! { "row {i}: {m}" })).collect::<Result<Vec<_>, _>>()?;
            let has_more = lut! { obj.get("has_more"); None | Some(Value::Null) => false; Some(Value::Bool(b)) => *b; Some(o) => return Err(fmt! { "has_more is not a bool: {o}" }); };
            let last_id = obj.get("last_id").and_then(Value::as_str).filter(|id| !id.is_empty()).map(str::to_owned);
            if has_more && last_id.is_none() { return Err("terminal list claims more rows without a last_id cursor".to_owned()); }
            Ok(build! { Self { terminals, last_id, has_more } })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, eqs, for_cases};
    use serde_json::json;

    #[test]
    fn decode_resources_direct_attach_and_pages() {
        let dec = TerminalResource::decode;
        let r = dec(json!({"id": "terminal_bash_s1", "object": "session.resource", "type": "terminal", "session_id": "conv_1", "name": "bash:s1", "environment": "default", "metadata": {"terminal_name": "bash", "session_key": "s1", "running": true, "tmux_socket": "/tmp/x", "tmux_target": "t", "future": 1}})).unwrap();
        let ag = dec(json!({"id": "terminal_claude_main", "name": "claude:main"})).unwrap();
        let direct = |u: &str| {
            dec(json!({"id": "t1", "metadata": {"direct_attach_url": u}}))
                .unwrap()
                .direct_attach_url
        };
        let ok = "ws://127.0.0.1:5000/v1/x?token=a";
        let page_dec = TerminalPage::decode;
        let p = page_dec(json!({"object": "list", "data": [{"id": "t1"}], "first_id": "t1", "last_id": "t1", "has_more": false})).unwrap();
        asserts! { !r.is_agent_terminal(); !r.is_agent_terminal; ag.is_agent_terminal(); ag.is_agent_terminal; !page_dec(json!({"data": [], "has_more": null})).unwrap().has_more; }
        eqs! {
            (r.id.as_str(), r.terminal_name.as_str(), r.session_key.as_str(), r.running, r.environment.as_deref()) => ("terminal_bash_s1", "bash", "s1", Some(true), Some("default"));
            (r.display_label().as_str(), ag.terminal_name.as_str(), ag.session_key.as_str(), ag.running) => ("bash · s1", "claude", "main", None);
            dec(json!({"id": "terminal_x"})).unwrap().display_label() => "terminal_x";
            (direct(ok).as_deref(), direct("wss://evil.example/x"), direct("ws://127.0.0.1.evil.example/x")) => (Some(ok), None, None);
            page_dec(json!([])).map(|p| p.has_more) => Err("terminal list is not a JSON object".into());
            (p.terminals.len(), p.has_more) => (1, false);
        }
        for_cases! { bad in { json!([]); json!({"type": "terminal"}); json!({"id": "a/b"}); json!({"id": "t", "type": "environment"}); json!({"id": "t", "metadata": []}); json!({"id": "t", "metadata": {"running": "yes"}}); } { assert!(dec(bad).is_err()); }}
        for_cases! { bad in { json!({"data": [], "has_more": "yes"}); json!({"data": [], "has_more": true}); json!({"data": [{"id": "t", "type": "file"}]}); json!({}); } { assert!(page_dec(bad).is_err()); }}
    }
}
