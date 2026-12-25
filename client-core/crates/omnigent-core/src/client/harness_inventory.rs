//! A harness's MCP servers, skills and plugins on a host, for its Settings page.

use std::collections::BTreeMap;

use serde_json::Value;

use super::json::Obj;
use super::requests::{
    host_path, invalid_identifier, invalid_input, malformed, uncertain, validate_identifier,
    validate_ids,
};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;
use crate::slash::Skill;

/// The family of a native harness whose inventory the page lists: `claude`, `codex`, `cursor` or `pi`; `None` for any other harness.
#[must_use]
pub fn inventory_family(harness: &str) -> Option<&'static str> {
    crate::macros::str_table! { harness;
        "claude-native" => "claude", "codex-native" => "codex",
        "cursor-native" => "cursor", "pi-native" => "pi",
    }
}

/// Whether a family's skills open a page with their contents (not Pi's).
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "harness_skill_pages_open"))]
pub fn skill_pages_open(family: &str) -> bool {
    matches!(family, "claude" | "codex" | "cursor")
}

/// An MCP server's name as the web shows it: a known brand's spelling, else lower case.
#[must_use]
pub fn mcp_server_display_name(name: &str) -> String {
    const BRANDS: [&str; 12] = [
        "GitHub",
        "GitLab",
        "Linear",
        "Slack",
        "Jira",
        "Confluence",
        "Notion",
        "Figma",
        "Sentry",
        "PagerDuty",
        "Glean",
        "Databricks",
    ];
    BRANDS
        .iter()
        .find(|brand| brand.eq_ignore_ascii_case(name.trim()))
        .map_or_else(|| name.to_lowercase(), |brand| (*brand).to_owned())
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct HostMcpServer => "MCP server configured on a host's harness." {
        pub name: String, pub harness: String, pub plugin: Option<String>,
        pub source_id: Option<String>, pub url_host: Option<String>, pub enabled: Option<bool>,
        pub managed: bool, pub locked: bool, pub auth_status: Option<String>, pub sign_in_url: Option<String>,
    }
}

impl HostMcpServer {
    /// The host reports an Omnigent on/off switch for it: a Claude or Codex server with a known state.
    #[must_use]
    pub fn has_switch(&self) -> bool {
        self.enabled.is_some() && matches!(self.harness.as_str(), "claude" | "codex")
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct HostPlugin => "Plugin installed for Claude." {
        pub id: Option<String>, pub name: String, pub marketplace: String,
        pub version: Option<String>, pub description: Option<String>, pub enabled: bool,
        pub skills: Vec<(Option<String>, String)>, pub mcp_servers: Vec<(Option<String>, String)>,
        pub has_skill_entries: bool, pub has_mcp_entries: bool, pub has_hooks: bool, pub has_commands: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct McpRow => "A row of the MCP servers tab." {
        pub id: String, pub title: String, pub detail: Option<String>, pub plugin: Option<String>,
        pub is_off: bool, pub name: String, pub source_id: Option<String>, pub switch: Option<McpSwitch>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct McpSwitch => "An MCP server's Omnigent on/off switch." {
        pub harness: String, pub enabled: bool, pub locked: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "InventorySkill"))] pub struct SkillRow => "Skills tab or plugin skill row." {
        pub name: String, pub title: String, pub description: String, pub source_id: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct PluginRow => "A row of the Plugins tab." {
        pub id: String, pub name: String, pub detail: String, pub description: Option<String>,
        pub skills: Vec<SkillRow>, pub mcp_servers: Vec<McpRow>,
        pub skills_notice: Option<String>, pub mcp_notice: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct HarnessInventory => "A harness's inventory on a host." {
        pub mcp_servers: Vec<McpRow>, pub skills: Vec<SkillRow>, pub plugins: Vec<PluginRow>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "SkillContentRecord"))] pub struct SkillContent => "Skill contents (`SKILL.md`)." {
        pub name: String, pub description: String, pub content: String, pub truncated: bool,
    }
}

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] #[cfg_attr(feature = "uniffi", uniffi(name = "InventoryReadState"))] pub enum InventoryRead => "Outcome of an inventory read." {
        Loaded, Failed, Unsupported,
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct HostInventory => "A harness's inventory on a host and read states." {
        pub inventory: HarnessInventory, pub mcp_servers: InventoryRead,
        pub skills: InventoryRead, pub plugins: InventoryRead,
    }
}

const fn read_state<V>(result: &Result<V, SessionError>) -> InventoryRead {
    match result {
        Ok(_) => InventoryRead::Loaded,
        Err(SessionError::HttpStatus { status: 501 }) => InventoryRead::Unsupported,
        Err(_) => InventoryRead::Failed,
    }
}

fn plural(count: usize, one: &str, many: &str) -> String {
    format!("{count} {}", if count == 1 { one } else { many })
}

fn join(parts: impl IntoIterator<Item = Option<String>>) -> Option<String> {
    let parts: Vec<String> = parts.into_iter().flatten().collect();
    (!parts.is_empty()).then(|| parts.join(" \u{00B7} "))
}

fn mcp_row(family: &str, server: &HostMcpServer) -> McpRow {
    let plugin_part = server
        .plugin
        .as_ref()
        .map(|plugin| format!("plugin:{plugin}:"))
        .unwrap_or_default();
    McpRow {
        id: server
            .source_id
            .clone()
            .unwrap_or_else(|| format!("{family}:{plugin_part}{}", server.name)),
        title: mcp_server_display_name(&server.name),
        detail: join([
            server
                .plugin
                .as_ref()
                .map(|plugin| format!("{plugin} plugin")),
            server.url_host.clone(),
        ]),
        plugin: server.plugin.clone(),
        switch: server
            .enabled
            .filter(|_| server.has_switch())
            .map(|enabled| McpSwitch {
                harness: server.harness.clone(),
                enabled,
                locked: server.locked,
            }),
        is_off: server.enabled == Some(false),
        name: server.name.clone(),
        source_id: server.source_id.clone(),
    }
}

/// The inventory's tabs from what the host reported (`buildInventoryContext`).
#[must_use]
pub fn harness_inventory(
    family: &str,
    servers: &[HostMcpServer],
    skills: &[Skill],
    plugins: Option<&[HostPlugin]>,
) -> HarnessInventory {
    let servers: Vec<&HostMcpServer> = servers.iter().filter(|s| s.harness == family).collect();
    let mut plugin_skills: BTreeMap<String, Vec<String>> = BTreeMap::new();
    let mut plain = Vec::new();
    for skill in skills {
        match skill
            .name
            .split_once(':')
            .filter(|(plugin, _)| !plugin.is_empty())
        {
            Some((plugin, name)) => plugin_skills
                .entry(plugin.to_owned())
                .or_default()
                .push(name.to_owned()),
            None => plain.push(SkillRow {
                name: skill.name.clone(),
                title: skill.name.clone(),
                description: skill.description.clone(),
                source_id: None,
            }),
        }
    }
    let plugins = plugins.map_or_else(
        || legacy_plugins(family, &plugin_skills, &servers),
        |plugins| {
            plugins
                .iter()
                .map(|plugin| plugin_row(family, plugin, &servers))
                .collect()
        },
    );
    HarnessInventory {
        mcp_servers: servers
            .iter()
            .map(|server| mcp_row(family, server))
            .collect(),
        skills: plain,
        plugins,
    }
}

fn plugin_skill(plugin: &str, title: &str, source_id: Option<String>) -> SkillRow {
    SkillRow {
        name: format!("{plugin}:{title}"),
        title: title.to_owned(),
        description: String::new(),
        source_id,
    }
}

fn legacy_plugins(
    family: &str,
    plugin_skills: &BTreeMap<String, Vec<String>>,
    servers: &[&HostMcpServer],
) -> Vec<PluginRow> {
    let mut names: Vec<String> = plugin_skills.keys().cloned().collect();
    for server in servers {
        if let Some(plugin) = &server.plugin
            && !names.contains(plugin)
        {
            names.push(plugin.clone());
        }
    }
    names
        .into_iter()
        .map(|name| {
            let skills: Vec<SkillRow> = plugin_skills
                .get(&name)
                .into_iter()
                .flatten()
                .map(|skill| plugin_skill(&name, skill, None))
                .collect();
            let mcp_servers: Vec<McpRow> = servers
                .iter()
                .filter(|server| server.plugin.as_deref() == Some(name.as_str()))
                .map(|server| mcp_row(family, server))
                .collect();
            PluginRow {
                id: format!("{family}:{name}"),
                detail: plugin_detail(
                    None,
                    None,
                    None,
                    skills.len(),
                    mcp_servers.len(),
                    false,
                    false,
                ),
                name,
                description: None,
                skills,
                mcp_servers,
                skills_notice: None,
                mcp_notice: None,
            }
        })
        .collect()
}

#[allow(
    clippy::fn_params_excessive_bools,
    reason = "the parts of the web's one-line plugin detail"
)]
fn plugin_detail(
    version: Option<&str>,
    marketplace: Option<&str>,
    enabled: Option<bool>,
    skills: usize,
    mcp_servers: usize,
    hooks: bool,
    commands: bool,
) -> String {
    join([
        version.map(|version| format!("v{version}")),
        marketplace.map(str::to_owned),
        enabled.map(|on| if on { "Enabled" } else { "Disabled" }.to_owned()),
        Some(plural(skills, "skill", "skills")),
        Some(plural(mcp_servers, "MCP", "MCPs")),
        hooks.then(|| "Hooks".to_owned()),
        commands.then(|| "Commands".to_owned()),
    ])
    .unwrap_or_default()
}

fn plugin_row(family: &str, plugin: &HostPlugin, servers: &[&HostMcpServer]) -> PluginRow {
    let id = plugin
        .id
        .clone()
        .unwrap_or_else(|| format!("{family}:{}@{}", plugin.name, plugin.marketplace));
    let mcp_servers: Vec<McpRow> = if plugin.mcp_servers.is_empty() {
        servers
            .iter()
            .filter(|server| server.plugin.as_deref() == Some(plugin.name.as_str()))
            .map(|server| mcp_row(family, server))
            .collect()
    } else {
        plugin
            .mcp_servers
            .iter()
            .map(|(entry, name)| {
                let inventory = servers.iter().find(|server| {
                    server.plugin.as_deref() == Some(plugin.name.as_str())
                        && server.name == *name
                        && entry
                            .as_ref()
                            .is_none_or(|entry| server.source_id.as_ref() == Some(entry))
                });
                McpRow {
                    id: entry.clone().unwrap_or_else(|| format!("{id}:{name}")),
                    title: mcp_server_display_name(name),
                    detail: None,
                    plugin: Some(plugin.name.clone()),
                    is_off: inventory.is_some_and(|server| server.enabled == Some(false)),
                    name: name.clone(),
                    source_id: entry.clone(),
                    switch: None,
                }
            })
            .collect()
    };
    let skills: Vec<_> = plugin
        .skills
        .iter()
        .map(|(entry, name)| plugin_skill(&plugin.name, name, entry.clone()))
        .collect();
    let mcp_notice = if !plugin.enabled {
        Some("This plugin is disabled. Enable it in Claude Code to inspect MCP tools.".to_owned())
    } else if !plugin.has_mcp_entries {
        Some("Update {host} to inspect installed plugin MCP tools.".to_owned())
    } else {
        None
    };
    PluginRow {
        detail: plugin_detail(
            plugin.version.as_deref(),
            Some(plugin.marketplace.as_str()),
            Some(plugin.enabled),
            skills.len(),
            mcp_servers.len(),
            plugin.has_hooks,
            plugin.has_commands,
        ),
        id,
        name: plugin.name.clone(),
        description: plugin.description.clone().filter(|text| !text.is_empty()),
        skills_notice: (!plugin.has_skill_entries)
            .then(|| "Update {host} to read installed plugin skills.".to_owned()),
        skills,
        mcp_servers,
        mcp_notice,
    }
}

fn mcp_server_from(value: &Value) -> Result<HostMcpServer, String> {
    let obj = Obj::of(value, "MCP server")?;
    let enabled = match obj.get("enabled") {
        None | Some(Value::Null) => None,
        Some(Value::Bool(on)) => Some(*on),
        Some(Value::String(text)) => Some(text == "true"),
        Some(other) => return Err(format!("`enabled` is not a boolean: {other}")),
    };
    decode_obj! { obj => HostMcpServer {
        name: req_str, harness: req_str, plugin: str, source_id: str, url_host: str, = enabled,
        managed: bool, locked: bool, auth_status: str, sign_in_url: str,
    }}
}

type Entries = Vec<(Option<String>, String)>;

fn entries(obj: Obj<'_>, key: &str, names: &str) -> Result<(Entries, bool), String> {
    if obj.opt_arr(key)?.is_some() {
        return Ok((
            obj.map_objs(key, |e| Ok((Some(e.req_str("id")?), e.req_str("name")?)))?,
            true,
        ));
    }
    Ok((
        obj.strs(names)?.into_iter().map(|n| (None, n)).collect(),
        false,
    ))
}

fn plugin_from(value: &Value) -> Result<HostPlugin, String> {
    let obj = Obj::of(value, "plugin")?;
    let (skills, has_skill_entries) = entries(obj, "skill_entries", "skills")?;
    let (mcp_servers, has_mcp_entries) = entries(obj, "mcp_entries", "mcp_servers")?;
    decode_obj! { obj => HostPlugin {
        id: str, name: req_str, marketplace: str_or, version: str, description: str, enabled: bool,
        = skills, = mcp_servers, = has_skill_entries, = has_mcp_entries,
        has_hooks: bool, has_commands: bool,
    }}
}

impl<T: HttpTransport> ClientCore<T> {
    /// `harness`'s MCP servers, skills and plugins on `host_id`, as its Settings page lists them: each read on its own, so one failing leaves the others.
    pub async fn host_harness_inventory(
        &self,
        host_id: &str,
        harness: &str,
    ) -> Result<HostInventory, SessionError> {
        self.host_inventory(host_id, harness, true).await
    }

    /// As [`Self::host_harness_inventory`], with the plugins read from Claude's plugin list when `plugin_list` (Settings, which shows installed but disabled plugins too), else from the `plugin:skill` names and the MCP servers' plugins: only the active ones, as the web's import review shows them.
    pub async fn host_inventory(
        &self,
        host_id: &str,
        harness: &str,
        plugin_list: bool,
    ) -> Result<HostInventory, SessionError> {
        let family = inventory_family(harness).ok_or_else(|| {
            invalid_input(format!(
                "{harness} lists no MCP servers, skills or plugins."
            ))
        })?;
        validate_identifier(host_id)?;
        let servers = self.host_mcp_servers(host_id).await;
        let skills = self.host_skills(host_id, harness, "~", None).await;
        let plugins = if family == "claude" && plugin_list {
            self.host_plugins(host_id).await
        } else {
            Ok(None)
        };
        let both_failed = servers.is_err() && skills.is_err();
        let plugins_read = if plugins
            .as_ref()
            .is_ok_and(|found| found.is_some() || !both_failed)
        {
            InventoryRead::Loaded
        } else {
            InventoryRead::Failed
        };
        let inventory = harness_inventory(
            family,
            servers.as_deref().unwrap_or_default(),
            skills
                .as_ref()
                .map(|catalog| catalog.skills.as_slice())
                .unwrap_or_default(),
            plugins.as_ref().ok().and_then(Option::as_deref),
        );
        Ok(HostInventory {
            mcp_servers: read_state(&servers),
            skills: read_state(&skills),
            plugins: plugins_read,
            inventory,
        })
    }

    /// The MCP servers every harness on `host_id` has configured.
    pub async fn host_mcp_servers(
        &self,
        host_id: &str,
    ) -> Result<Vec<HostMcpServer>, SessionError> {
        self.get_list_opt(
            &host_path(host_id, "/mcp-servers")?,
            &[],
            "mcp_servers",
            mcp_server_from,
        )
        .await
    }

    /// Turns a row's server on or off for Omnigent sessions of its harness on `host_id` (`PUT /v1/hosts/{id}/mcp-servers/enabled`), as the web's switch; the server as it is now.
    pub async fn set_host_mcp_server_enabled(
        &self,
        host_id: &str,
        row: &McpRow,
        enabled: bool,
    ) -> Result<HostMcpServer, SessionError> {
        let path = host_path(host_id, "/mcp-servers/enabled")?;
        let Some(switch) = row.switch.as_ref().filter(|switch| !switch.locked) else {
            return Err(invalid_identifier(&row.name));
        };
        let body = json_map!(
            "harness" => switch.harness, "server" => row.name, "enabled" => enabled;
            "plugin" => row.plugin.as_ref(), "source_id" => row.source_id.as_ref(),
        );
        dispatch!(self, self.write_json("PUT", &path, &body).await)?
            .get("server")
            .ok_or_else(|| "`server` is missing".to_owned())
            .and_then(mcp_server_from)
            .map_err(|detail| uncertain(format!("unreadable {path} answer: {detail}")))
    }

    /// Claude's plugins on `host_id`; `None` from a host or server too old to list them (404 or 501), whose plugins come from the skill and server names instead.
    pub async fn host_plugins(
        &self,
        host_id: &str,
    ) -> Result<Option<Vec<HostPlugin>>, SessionError> {
        let path = host_path(host_id, "/plugins")?;
        match dispatch!(self, self.get_json(&path, &[]).await) {
            Err(SessionError::HttpStatus { status: 404 | 501 }) => Ok(None),
            Err(error) => Err(error),
            Ok(value) => Obj::of(&value, &path)
                .and_then(|o| o.list("plugins", plugin_from))
                .map(Some)
                .map_err(malformed(&path)),
        }
    }

    /// A skill's contents on `host_id` for `harness` (`plugin:skill` with its `source_id` for a plugin's skill).
    pub async fn host_skill_content(
        &self,
        host_id: &str,
        harness: &str,
        name: &str,
        source_id: Option<&str>,
    ) -> Result<SkillContent, SessionError> {
        validate_ids(&[host_id, harness])?;
        let plain = !name.is_empty()
            && name
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || b"-_.:".contains(&byte))
            && !name.starts_with('.');
        if !plain {
            return Err(invalid_identifier(name));
        }
        let path = format!("/v1/hosts/{host_id}/harnesses/{harness}/skills/{name}");
        let query: Vec<(&str, String)> = source_id
            .map(|id| vec![("source_id", id.to_owned())])
            .unwrap_or_default();
        self.get_decoded(&path, &query, |value| {
            let obj = Obj::of(value, &path)?;
            decode_obj! { obj => SkillContent { name: req_str, description: str_or, content: req_str, truncated: bool } }
        })
        .await
    }
}

#[cfg(test)]
#[path = "harness_inventory_tests.rs"]
mod tests;
