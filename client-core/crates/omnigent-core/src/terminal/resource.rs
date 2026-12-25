//! The terminal resource object and its list page.

use serde_json::{Map, Value};

use crate::attachments::policy::is_identifier;
use crate::macros::pub_structs;

/// Resource ids of the agent's own terminal (the harness pane behind Chat/Terminal), as opposed to user shells.
pub const AGENT_TERMINAL_IDS: [&str; 13] = [
    "terminal_tui_main",
    "terminal_claude_main",
    "terminal_codex_main",
    "terminal_opencode_main",
    "terminal_pi_main",
    "terminal_cursor_main",
    "terminal_kiro_main",
    "terminal_goose_main",
    "terminal_qwen_main",
    "terminal_antigravity_main",
    "terminal_kimi_main",
    "terminal_hermes_main",
    "terminal_devin_main",
];

/// Prefix every server-advertised loopback attach URL must have.
pub const DIRECT_ATTACH_PREFIX: &str = "ws://127.0.0.1:";

pub_structs! {
    /// One terminal resource.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct TerminalResource {
        pub id: String => "Opaque resource id used in every terminal route, for example `terminal_bash_s1`.",
        pub session_id: Option<String> => "The owning session, when the payload names one.",
        pub terminal_name: String => "The declared terminal name, for example `bash` (`metadata.terminal_name`, else the part of `name` before `:`).",
        pub session_key: String => "The session key, for example `s1` or `main` (`metadata.session_key`, else the part of `name` after `:`).",
        pub running: Option<bool> => "Whether the tmux session is running. `None` when the runner did not say.",
        pub environment: Option<String> => "The environment resource the terminal runs in, if reported.",
        pub direct_attach_url: Option<String> => "A validated loopback attach URL, owner-only and only when the runner shares this machine.",
        pub raw: Map<String, Value> => "The object as sent.",
    }
}

impl TerminalResource {
    /// Decodes one resource object.
    /// # Errors
    /// A description when the value is not an object, has no identifier `id`, or has a `type` other than `terminal`.
    pub fn decode(value: Value) -> Result<Self, String> {
        let Value::Object(raw) = value else {
            return Err("terminal resource is not a JSON object".to_owned());
        };
        let id = match raw.get("id") {
            Some(Value::String(id)) if is_identifier(id) => id.clone(),
            Some(other) => return Err(format!("terminal resource id is invalid: {other}")),
            None => return Err("terminal resource has no id".to_owned()),
        };
        match raw.get("type") {
            Some(Value::String(kind)) if kind == "terminal" => {}
            None => {}
            Some(other) => return Err(format!("resource {id} has type {other}, not terminal")),
        }
        let metadata = match raw.get("metadata") {
            None | Some(Value::Null) => None,
            Some(Value::Object(metadata)) => Some(metadata),
            Some(other) => return Err(format!("resource {id} metadata is not an object: {other}")),
        };
        let meta_string = |key: &str| {
            metadata
                .and_then(|metadata| metadata.get(key))
                .and_then(Value::as_str)
                .filter(|value| !value.is_empty())
                .map(str::to_owned)
        };
        let name = raw.get("name").and_then(Value::as_str).unwrap_or_default();
        let (name_terminal, name_key) = name.split_once(':').unwrap_or((name, ""));
        let terminal_name = meta_string("terminal_name").unwrap_or_else(|| {
            if name_terminal.is_empty() {
                id.clone()
            } else {
                name_terminal.to_owned()
            }
        });
        let session_key = meta_string("session_key").unwrap_or_else(|| name_key.to_owned());
        let running = match metadata.and_then(|metadata| metadata.get("running")) {
            None | Some(Value::Null) => None,
            Some(Value::Bool(running)) => Some(*running),
            Some(other) => return Err(format!("resource {id} running is not a bool: {other}")),
        };
        let direct_attach_url =
            meta_string("direct_attach_url").filter(|url| url.starts_with(DIRECT_ATTACH_PREFIX));
        Ok(Self {
            session_id: raw
                .get("session_id")
                .and_then(Value::as_str)
                .map(str::to_owned),
            environment: raw
                .get("environment")
                .and_then(Value::as_str)
                .map(str::to_owned),
            id,
            terminal_name,
            session_key,
            running,
            direct_attach_url,
            raw,
        })
    }

    /// Whether this is the agent's own terminal rather than a user shell.
    #[must_use]
    pub fn is_agent_terminal(&self) -> bool {
        AGENT_TERMINAL_IDS.contains(&self.id.as_str())
    }

    /// The display label, `bash · s1`, or just the name without a session key.
    #[must_use]
    pub fn display_label(&self) -> String {
        if self.session_key.is_empty() {
            self.terminal_name.clone()
        } else {
            format!("{} · {}", self.terminal_name, self.session_key)
        }
    }
}

pub_structs! {
    /// One page of `GET /v1/sessions/{id}/resources/terminals`.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct TerminalPage {
        pub terminals: Vec<TerminalResource> => "The terminals, in the requested order.",
        pub last_id: Option<String> => "The cursor for the next page, when there is one.",
        pub has_more: bool => "Whether more rows follow.",
    }
}

impl TerminalPage {
    /// Decodes a `PaginatedList` body.
    /// # Errors
    /// A description when the body has no `data` array, or an element is not a terminal resource (non-terminal rows are an error here because this route is typed).
    pub fn decode(value: Value) -> Result<Self, String> {
        let Value::Object(mut object) = value else {
            return Err("terminal list is not a JSON object".to_owned());
        };
        let Some(Value::Array(rows)) = object.remove("data") else {
            return Err("terminal list has no data array".to_owned());
        };
        let terminals = rows
            .into_iter()
            .enumerate()
            .map(|(index, row)| {
                TerminalResource::decode(row).map_err(|message| format!("row {index}: {message}"))
            })
            .collect::<Result<Vec<_>, _>>()?;
        let has_more = match object.get("has_more") {
            None | Some(Value::Null) => false,
            Some(Value::Bool(has_more)) => *has_more,
            Some(other) => return Err(format!("has_more is not a bool: {other}")),
        };
        let last_id = object
            .get("last_id")
            .and_then(Value::as_str)
            .filter(|id| !id.is_empty())
            .map(str::to_owned);
        if has_more && last_id.is_none() {
            return Err("terminal list claims more rows without a last_id cursor".to_owned());
        }
        Ok(Self {
            terminals,
            last_id,
            has_more,
        })
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn decode_resources_direct_attach_and_pages() {
        let dec = TerminalResource::decode;
        let r = dec(json!({
            "id": "terminal_bash_s1", "object": "session.resource", "type": "terminal",
            "session_id": "conv_1", "name": "bash:s1", "environment": "default",
            "metadata": {"terminal_name": "bash", "session_key": "s1", "running": true,
                         "tmux_socket": "/tmp/x", "tmux_target": "t", "future": 1}
        }))
        .unwrap();
        assert_eq!(r.id, "terminal_bash_s1");
        assert_eq!(
            (r.terminal_name.as_str(), r.session_key.as_str()),
            ("bash", "s1")
        );
        assert_eq!(
            (r.running, r.environment.as_deref()),
            (Some(true), Some("default"))
        );
        assert_eq!(r.display_label(), "bash · s1");
        assert!(!r.is_agent_terminal() && r.raw["metadata"]["future"] == 1);

        let ag = dec(json!({"id": "terminal_claude_main", "name": "claude:main"})).unwrap();
        assert_eq!(
            (ag.terminal_name.as_str(), ag.session_key.as_str()),
            ("claude", "main")
        );
        assert_eq!(ag.running, None);
        assert!(ag.is_agent_terminal());
        assert_eq!(
            dec(json!({"id": "terminal_x"})).unwrap().display_label(),
            "terminal_x"
        );

        let direct = |u: &str| {
            dec(json!({"id": "t1", "metadata": {"direct_attach_url": u}}))
                .unwrap()
                .direct_attach_url
        };
        let ok = "ws://127.0.0.1:5000/v1/x?token=a";
        assert_eq!(direct(ok).as_deref(), Some(ok));
        assert_eq!(direct("wss://evil.example/x"), None);
        assert_eq!(direct("ws://127.0.0.1.evil.example/x"), None);

        for bad in [
            json!([]),
            json!({"type": "terminal"}),
            json!({"id": "a/b"}),
            json!({"id": "t", "type": "environment"}),
            json!({"id": "t", "metadata": []}),
            json!({"id": "t", "metadata": {"running": "yes"}}),
        ] {
            assert!(dec(bad).is_err());
        }

        let page_dec = TerminalPage::decode;
        let non_obj = page_dec(json!([])).map(|p| p.has_more);
        assert_eq!(non_obj, Err("terminal list is not a JSON object".into()));
        assert!(
            !page_dec(json!({"data": [], "has_more": null}))
                .unwrap()
                .has_more
        );
        let p = page_dec(json!({"object": "list", "data": [{"id": "t1"}], "first_id": "t1", "last_id": "t1", "has_more": false})).unwrap();
        assert_eq!((p.terminals.len(), p.has_more), (1, false));
        for bad in [
            json!({"data": [], "has_more": "yes"}),
            json!({"data": [], "has_more": true}),
            json!({"data": [{"id": "t", "type": "file"}]}),
            json!({}),
        ] {
            assert!(page_dec(bad).is_err());
        }
    }
}
