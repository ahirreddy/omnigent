//! Custom agents: the create form's bundle, and the rows and configuration Settings edits.

use std::collections::BTreeMap;

use serde_json::{Map, Value, json};

use crate::client::json::{as_object, opt_array, opt_bool, opt_object, opt_str, opt_u64, req_str};
use crate::macros::{build, choose, methods, pub_consts, pub_enums, pub_structs, table};

pub_consts! {
    pub const AGENT_HARNESSES: [(&str, &str); 6] = table! {
        ("claude-sdk", "Claude SDK"), ("codex", "Codex"), ("cursor", "Cursor"),
        ("pi", "Pi"), ("antigravity", "Antigravity"), ("copilot", "Copilot")
    } => "The harnesses a custom agent can run on, in menu order (the web's `BRAIN_HARNESS_LABELS`).";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum McpServerDraft {
        Stdio { name: String, command: String, args: Vec<String>, env: BTreeMap<String, String> },
        Http { name: String, url: String, headers: BTreeMap<String, String> }
    }
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum CredentialAction { #[default] Keep, Replace, Remove }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AgentRemoval { Removed, InUse { message: String } }
}

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct AgentDraft {
        pub name: String, pub description: String, pub instructions: String, pub harness: String, pub model: String, pub mcp_servers: Vec<McpServerDraft>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ManagedAgent {
        pub id: String, pub name: String, pub description: Option<String>, pub harness: Option<String>, pub created_at: Option<u64>, pub updated_at: Option<u64>, pub builtin: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct AgentMcpServer {
        pub name: String, pub transport: String, pub url: Option<String>, pub command: Option<String>, pub args: Vec<String>, pub editable: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub description: String, #[cfg_attr(feature = "uniffi", uniffi(default))] pub credential_names: Vec<String>,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct CredentialEdit { pub name: String, pub value: String, pub action: CredentialAction, pub existing: bool }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct McpServerEdit {
        pub name: String, pub transport: String, pub description: String, pub url: String, pub command: String, pub args: Vec<String>, pub credentials: Vec<CredentialEdit>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct AgentConfig {
        pub id: String, pub name: String, pub version: u64, pub description: Option<String>, pub instructions: Option<String>,
        pub model: Option<String>, pub harness: Option<String>, pub mcp_servers: Vec<AgentMcpServer>, pub etag: Option<String>,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct AgentConfigEdit {
        pub description: String, pub instructions: String, pub model: String, pub harness: String, pub removed_mcp_servers: Vec<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub mcp_servers: Vec<McpServerEdit>,
    }
    #[derive(Debug, Clone, PartialEq)] pub struct BundledSession { pub receipt: crate::creation::CreationReceipt, pub launch: crate::fork::RunnerLaunch }
}

impl AgentDraft {
    methods! {
        #[must_use] pub fn problem(&self) -> Option<String> => "Why the draft cannot be saved, or `None` when it can." {
            let name = self.name.trim();
            if name.is_empty() { Some("Name the agent.".to_owned()) }
            else if !is_agent_name(name) { Some("Use only letters, numbers, hyphens and underscores in the name.".into()) }
            else if self.model.trim().is_empty() { Some("Enter a model.".to_owned()) }
            else if self.harness.trim().is_empty() { Some("Choose a harness.".to_owned()) }
            else { None }
        }
        #[must_use] pub fn config_yaml(&self) -> String => "The bundle's `config.yaml`." {
            let mut lines = vec![format!("spec_version: 1\n\nname: {}", self.name.trim())];
            let desc = self.description.trim();
            if !desc.is_empty() { lines.push(format!("description: {}", yaml_quote(desc))); }
            lines.push(format!("\nexecutor:\n  type: omnigent\n  model: {}\n  config:\n    harness: {}\n\ntools:\n  builtins:\n    - web_search\n    - web_fetch", yaml_quote(self.model.trim()), yaml_quote(self.harness.trim())));
            for server in &self.mcp_servers { server.push_yaml(&mut lines); }
            lines.push(String::new());
            if !self.instructions.trim().is_empty() { lines.push("instructions: AGENTS.md\n".into()); }
            lines.join("\n")
        }
        #[must_use] pub fn bundle(&self) -> Vec<u8> => "The `.tar.gz` bundle `POST /v1/agents` installs." {
            let mut files = vec![("config.yaml", self.config_yaml().into_bytes())];
            let instructions = self.instructions.trim();
            if !instructions.is_empty() { files.push(("AGENTS.md", instructions.as_bytes().to_vec())); }
            gzip_stored(&tar(&files))
        }
    }
}

impl McpServerDraft {
    methods! {
        fn push_yaml(&self, lines: &mut Vec<String>) {
            match self {
                Self::Stdio { name, command, args, env } => {
                    if name.trim().is_empty() || command.trim().is_empty() { return; }
                    lines.extend([format!("  {}:", name.trim()), "    type: mcp".into(), format!("    command: {}", yaml_quote(command.trim()))]);
                    if !args.is_empty() { lines.push(format!("    args: [{}]", args.iter().map(|a| yaml_quote(a)).collect::<Vec<_>>().join(", "))); }
                    push_map(lines, "env", env);
                }
                Self::Http { name, url, headers } => {
                    if name.trim().is_empty() || url.trim().is_empty() { return; }
                    lines.extend([format!("  {}:", name.trim()), "    type: mcp".into(), format!("    url: {}", yaml_quote(url.trim()))]);
                    push_map(lines, "headers", headers);
                }
            }
        }
    }
}

impl ManagedAgent {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one agent row.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "agent")?;
            Ok(build! { Self {
                id: req_str(o, "id")?, name: opt_str(o, "name")?.unwrap_or_default(), description: opt_str(o, "description")?,
                harness: opt_str(o, "harness")?, created_at: opt_u64(o, "created_at")?, updated_at: opt_u64(o, "updated_at")?,
                builtin: opt_bool(o, "builtin")?.unwrap_or(false),
            } })
        }
        #[must_use] pub fn harness_label(&self) -> String => "The harness display label." {
            let harness = self.harness.as_deref().unwrap_or_default();
            AGENT_HARNESSES.iter().find(|(id, _)| *id == harness)
                .map_or_else(|| crate::config::session::harness_label(self.harness.as_deref()), |(_, l)| (*l).to_owned())
        }
    }
}

impl AgentConfig {
    methods! {
        pub fn from_value(value: &Value, etag: Option<String>) -> Result<Self, String> => "Decodes a configuration body with its `ETag`.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "agent config")?;
            let mut mcp_servers = Vec::new();
            for (name, server) in opt_object(o, "mcp_servers")?.into_iter().flatten() {
                let s = as_object(server, "mcp server")?;
                let names = |k: &str| -> Result<Vec<String>, String> { Ok(opt_array(s, k)?.map(|is| is.iter().filter_map(Value::as_str).map(str::to_owned).collect()).unwrap_or_default()) };
                let transport = opt_str(s, "transport")?.unwrap_or_default();
                let credential_names = names(choose! { transport == "http" => "configured_header_names"; "configured_env_names" })?;
                mcp_servers.push(build! { AgentMcpServer {
                    name: name.clone(), url: opt_str(s, "url")?, command: opt_str(s, "command")?, args: names("args")?,
                    editable: opt_bool(s, "editable")?.unwrap_or(false) && matches!(transport.as_str(), "http" | "stdio"),
                    description: opt_str(s, "description")?.unwrap_or_default(), credential_names, transport,
                } });
            }
            Ok(build! { Self {
                id: req_str(o, "id")?, name: opt_str(o, "name")?.unwrap_or_default(), version: opt_u64(o, "version")?.unwrap_or(0),
                description: opt_str(o, "description")?, instructions: opt_str(o, "instructions")?, model: opt_str(o, "model")?,
                harness: opt_str(o, "harness")?, mcp_servers, etag,
            } })
        }
    }
}

methods! {
    #[must_use] pub fn is_agent_name(name: &str) -> bool => "The server's rule for agent names (`omnigent/spec/validator.py`)." {
        !name.is_empty() && name.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-'))
    }
    fn push_map(lines: &mut Vec<String>, key: &str, map: &BTreeMap<String, String>) {
        if map.is_empty() { return; }
        lines.push(format!("    {key}:"));
        for (k, v) in map { lines.push(format!("      {k}: {}", yaml_quote(v))); }
    }
    fn yaml_quote(value: &str) -> String {
        let special = value.chars().any(|c| ":\n\"'#{}[],&*?|>!%@`".contains(c));
        choose! { special || value.trim() != value || value.is_empty() => Value::String(value.to_owned()).to_string(); value.to_owned() }
    }
    #[must_use] pub fn key_value_lines(text: &str) -> BTreeMap<String, String> => "Parses `KEY=VALUE` or `KEY: VALUE` lines (env vars or headers), skipping blank lines." {
        text.lines().filter_map(|line| {
            let line = line.trim();
            let (sep, _) = line.char_indices().find(|(_, c)| matches!(c, '=' | ':')).filter(|(i, _)| *i > 0)?;
            Some((line.get(..sep)?.trim().to_owned(), line.get(sep + 1..)?.trim().to_owned()))
        }).collect()
    }
    fn padded(value: &[u8], width: usize) -> Vec<u8> { let mut f = value.to_vec(); f.resize(width, 0); f }
    fn octal(value: u64, width: usize) -> Vec<u8> { let d = width.saturating_sub(1); let mut f = format!("{value:0d$o}").into_bytes(); f.push(0); f }
    fn tar_header(name: &str, size: usize, checksum: &[u8]) -> Vec<u8> {
        [padded(name.as_bytes(), 100), octal(0o644, 8), octal(0, 8), octal(0, 8), octal(u64::try_from(size).unwrap_or_default(), 12), octal(0, 12), checksum.to_vec(), b"0".to_vec(), padded(b"", 100), b"ustar\0".to_vec(), b"00".to_vec(), padded(b"", 247)].concat()
    }
    fn tar(files: &[(&str, Vec<u8>)]) -> Vec<u8> {
        let mut archive = Vec::new();
        for (name, content) in files {
            let sum: u64 = tar_header(name, content.len(), b"        ").iter().map(|b| u64::from(*b)).sum();
            let checksum = [octal(sum, 7), b" ".to_vec()].concat();
            archive.extend(tar_header(name, content.len(), &checksum));
            archive.extend_from_slice(content);
            archive.resize(archive.len().next_multiple_of(512), 0);
        }
        archive.resize(archive.len() + 1024, 0);
        archive
    }
    fn gzip_stored(data: &[u8]) -> Vec<u8> {
        let mut out = vec![0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff];
        let mut chunks = data.chunks(usize::from(u16::MAX)).peekable();
        if chunks.peek().is_none() { out.extend_from_slice(&[1, 0, 0, 0xff, 0xff]); }
        while let Some(chunk) = chunks.next() {
            out.push(u8::from(chunks.peek().is_none()));
            let len = u16::try_from(chunk.len()).unwrap_or(u16::MAX);
            out.extend_from_slice(&len.to_le_bytes());
            out.extend_from_slice(&(!len).to_le_bytes());
            out.extend_from_slice(chunk);
        }
        out.extend_from_slice(&crc32(data).to_le_bytes());
        let size = u64::try_from(data.len()).unwrap_or_default() & u64::from(u32::MAX);
        out.extend_from_slice(&u32::try_from(size).unwrap_or_default().to_le_bytes());
        out
    }
    fn crc32(data: &[u8]) -> u32 {
        let mut crc = u32::MAX;
        for byte in data {
            crc ^= u32::from(*byte);
            for _ in 0..8 { crc = choose! { crc & 1 == 1 => (crc >> 1) ^ 0xEDB8_8320; crc >> 1 }; }
        }
        !crc
    }
    fn is_mcp_server_name(name: &str) -> bool {
        let mut chars = name.chars();
        chars.next().is_some_and(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-'))
            && name.chars().count() <= 128
            && chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '.'))
    }
    fn mcp_server_patch(edit: &McpServerEdit, original: Option<&AgentMcpServer>) -> Result<Map<String, Value>, String> {
        let (name, http) = (edit.name.as_str(), edit.transport == "http");
        if !http && edit.transport != "stdio" { return Err(format!("{name}: choose HTTP or a command.")); }
        let mut change = Map::new();
        if original.is_none() { change.insert("transport".into(), json!(edit.transport)); }
        let desc = edit.description.trim();
        if desc != original.map_or("", |s| s.description.as_str()) {
            change.insert("description".into(), choose! { desc.is_empty() => Value::Null; json!(desc) });
        }
        let (field, value, now) = choose! { http => ("url", edit.url.trim(), original.and_then(|s| s.url.as_deref())); ("command", edit.command.trim(), original.and_then(|s| s.command.as_deref())) };
        if original.is_none() || Some(value) != now {
            if value.is_empty() { return Err(format!("{name}: {field} is required.")); }
            if http && !(value.starts_with("http://") || value.starts_with("https://")) { return Err(format!("{name}: use an HTTP or HTTPS URL.")); }
            change.insert(field.into(), json!(value));
        }
        if !http && edit.args != original.map(|s| s.args.clone()).unwrap_or_default() { change.insert("args".into(), json!(edit.args)); }
        let (mut seen, mut creds) = (std::collections::BTreeSet::new(), Map::new());
        for c in &edit.credentials {
            let key = c.name.trim();
            if key.is_empty() { return Err(format!("{name}: enter a credential name.")); }
            if !seen.insert(key) { return Err(format!("{name}: credential names must be unique.")); }
            match c.action {
                CredentialAction::Replace if c.value == "[REDACTED]" => return Err("Enter a credential value, not a redaction placeholder.".into()),
                CredentialAction::Replace => { creds.insert(key.into(), json!(c.value)); }
                CredentialAction::Remove if c.existing => { creds.insert(key.into(), Value::Null); }
                CredentialAction::Remove | CredentialAction::Keep => {}
            }
        }
        if !creds.is_empty() { change.insert(choose! { http => "headers"; "env" }.into(), Value::Object(creds)); }
        Ok(change)
    }
    pub fn config_patch(current: &AgentConfig, edit: &AgentConfigEdit) -> Result<Value, String> => "The `PATCH /v1/agents/{id}` body: only the fields that differ from `current`.\n# Errors\nA user-facing reason; nothing should be sent." {
        let mut patch = Map::new();
        let desc = edit.description.trim();
        if desc != current.description.as_deref().unwrap_or_default().trim() {
            patch.insert("description".into(), choose! { desc.is_empty() => Value::Null; json!(desc) });
        }
        if edit.instructions != current.instructions.clone().unwrap_or_default() { patch.insert("instructions".into(), json!(edit.instructions)); }
        for (key, value, now) in [("model", edit.model.trim(), current.model.as_deref()), ("harness", edit.harness.trim(), current.harness.as_deref())] {
            if value.is_empty() { return Err(format!("Enter a {key}.")); }
            if Some(value) != now { patch.insert(key.into(), json!(value)); }
        }
        let mut servers: Map<String, Value> = edit.removed_mcp_servers.iter().map(|n| (n.clone(), Value::Null)).collect();
        for server in &edit.mcp_servers {
            let name = server.name.trim();
            if !is_mcp_server_name(name) { return Err("Enter a valid MCP server name (letters, numbers, _, - or .).".into()); }
            if servers.contains_key(name) { return Err("MCP server names must be unique.".into()); }
            let original = current.mcp_servers.iter().find(|s| s.name == name);
            if original.is_some_and(|s| !s.editable) { return Err(format!("{name} cannot be changed here.")); }
            let change = mcp_server_patch(server, original)?;
            if !change.is_empty() { servers.insert(name.to_owned(), Value::Object(change)); }
        }
        if !servers.is_empty() { patch.insert("mcp_servers".into(), Value::Object(servers)); }
        Ok(Value::Object(patch))
    }
}

#[cfg(test)]
#[path = "custom_agents_tests.rs"]
mod tests;
