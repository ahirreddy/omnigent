//! Custom agents: the create form's bundle and installed agent metadata.

use std::collections::BTreeMap;

use serde_json::Value;

use crate::json::Obj;
use crate::macros::{choose, decode_obj, methods, pub_consts, pub_enums, pub_structs, table};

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
}

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct AgentDraft {
        pub name: String, pub description: String, pub instructions: String, pub harness: String, pub model: String, pub mcp_servers: Vec<McpServerDraft>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ManagedAgent {
        pub id: String, pub name: String, pub description: Option<String>, pub harness: Option<String>, pub harness_label: String, pub created_at: Option<u64>, pub updated_at: Option<u64>, pub builtin: bool,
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
            let obj = Obj::of(value, "agent")?;
            let harness = obj.str("harness")?;
            let harness_label = managed_harness_label(harness.as_deref());
            decode_obj! { obj => Self {
                id: req_str, name: str_or, description: str, = harness, = harness_label,
                created_at: opt_u64, updated_at: opt_u64, builtin: bool,
            } }
        }
        #[must_use] pub fn harness_label(&self) -> String => "The harness display label." {
            managed_harness_label(self.harness.as_deref())
        }
    }
}

fn managed_harness_label(harness: Option<&str>) -> String {
    let raw = harness.unwrap_or_default();
    AGENT_HARNESSES
        .iter()
        .find(|(id, _)| *id == raw)
        .map_or_else(
            || crate::config::session::harness_label(harness),
            |(_, l)| (*l).to_owned(),
        )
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
}

#[cfg(test)]
#[path = "custom_agents_tests.rs"]
mod tests;
