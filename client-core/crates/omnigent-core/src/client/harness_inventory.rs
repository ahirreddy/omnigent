//! A harness's MCP servers, skills and plugins on a host, for its Settings page.

use std::collections::BTreeMap;

use serde_json::Value;

use super::json::{as_object, opt_array, opt_bool_or, opt_str, opt_strings, put_opt, req_str};
use super::requests::{
    host_path, invalid_identifier, invalid_input, malformed, uncertain, validate_identifier,
};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::{pub_enums, pub_structs};
use crate::slash::Skill;

/// The family of a native harness whose inventory the page lists: `claude`, `codex`, `cursor` or `pi`; `None` for any other harness.
#[must_use]
pub fn inventory_family(harness: &str) -> Option<&'static str> {
    match harness {
        "claude-native" => Some("claude"),
        "codex-native" => Some("codex"),
        "cursor-native" => Some("cursor"),
        "pi-native" => Some("pi"),
        _ => None,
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
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct HostMcpServer => "One MCP server a host's harness has configured (`McpServerSummary`)." {
        pub name: String => "Its configured name.",
        pub harness: String => "The family it belongs to.",
        pub plugin: Option<String> => "The plugin that ships it, if any.",
        pub source_id: Option<String> => "The plugin server's id.",
        pub url_host: Option<String> => "The host of an HTTP server's URL.",
        pub enabled: Option<bool> => "Turned off for Omnigent sessions; `None` where the harness can't say.",
        pub managed: bool => "Pinned for every user on the host by an organization.",
        pub locked: bool => "Its Omnigent switch is fixed by an organization's policy.",
        pub auth_status: Option<String> => "The host's sign-in manager's account state: `connected` or `sign_in_required`.",
        pub sign_in_url: Option<String> => "Where to finish signing in, with `sign_in_required`.",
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
    #[derive(Debug, Clone, PartialEq, Eq)] #[allow(clippy::struct_excessive_bools, reason = "independent facts the host reports about one plugin")] pub struct HostPlugin => "One plugin installed for Claude (`PluginSummary`)." {
        pub id: Option<String> => "Its id; `None` from an older host.",
        pub name: String => "Its name.",
        pub marketplace: String => "The marketplace it came from.",
        pub version: Option<String> => "Its version.",
        pub description: Option<String> => "What it does.",
        pub enabled: bool => "Turned on in Claude.",
        pub skills: Vec<(Option<String>, String)> => "Its skills: entry id and name, or names alone from an older host.",
        pub mcp_servers: Vec<(Option<String>, String)> => "Its MCP servers: entry id and name, or names alone from an older host.",
        pub has_skill_entries: bool => "The host reported entry ids for its skills.",
        pub has_mcp_entries: bool => "The host reported entry ids for its MCP servers.",
        pub has_hooks: bool => "It has hooks.",
        pub has_commands: bool => "It has commands.",
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct McpRow => "A row of the MCP servers tab." {
        pub id: String => "A stable id.",
        pub title: String => "The name as the web shows it.",
        pub detail: Option<String> => "The plugin and the URL's host, joined with \" · \".",
        pub plugin: Option<String> => "The plugin that ships it.",
        pub is_off: bool => "Turned off for Omnigent sessions.",
        pub name: String => "Its configured name, which the tool probe asks for.",
        pub source_id: Option<String> => "The plugin server's id, which the tool probe names.",
        pub switch: Option<McpSwitch> => "Its Omnigent on/off switch, where the host reports one.",
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct McpSwitch => "An MCP server's Omnigent on/off switch, as the web's `McpSwitch`." {
        pub harness: String => "The harness it belongs to (`claude` or `codex`), which a change names.",
        pub enabled: bool => "On for Omnigent sessions.",
        pub locked: bool => "An organization pins it, so it can't change here.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "InventorySkill"))] pub struct SkillRow => "A row of the Skills tab, or a plugin's skill." {
        pub name: String => "The name the skill page asks for: `review`, or `plugin:review`.",
        pub title: String => "The name it shows.",
        pub description: String => "What it does.",
        pub source_id: Option<String> => "The plugin skill's id, for its page.",
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct PluginRow => "A row of the Plugins tab, with its own page's lists." {
        pub id: String => "A stable id.",
        pub name: String => "Its name.",
        pub detail: String => "Version, marketplace, state and counts, joined with \" · \" (`pluginDetail`).",
        pub description: Option<String> => "What it does.",
        pub skills: Vec<SkillRow> => "Its skills.",
        pub mcp_servers: Vec<McpRow> => "Its MCP servers.",
        pub skills_notice: Option<String> => "Why its skills can't be read here: the host is older.",
        pub mcp_notice: Option<String> => "Why its MCP servers can't be inspected: off in Claude, or an older host.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct HarnessInventory => "A harness's inventory on a host, as its tabs list it." {
        pub mcp_servers: Vec<McpRow> => "MCP servers.",
        pub skills: Vec<SkillRow> => "Skills that no plugin ships.",
        pub plugins: Vec<PluginRow> => "Plugins.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "SkillContentRecord"))] pub struct SkillContent => "A skill's contents (`SkillContentResponse`)." {
        pub name: String => "The name asked for.",
        pub description: String => "What it does.",
        pub content: String => "`SKILL.md` without its frontmatter.",
        pub truncated: bool => "Cut at the host's 256 KiB limit.",
    }
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] #[cfg_attr(feature = "uniffi", uniffi(name = "InventoryReadState"))] pub enum InventoryRead => "How one of the inventory's reads went." {
        Loaded => "It answered.",
        Failed => "It failed: \"Couldn't load … from {host}.\"",
        Unsupported => "The host is too old to answer (501): \"Please update host {host} to list MCP servers.\"",
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct HostInventory => "A harness's inventory on a host and how each of its reads went." {
        pub inventory: HarnessInventory => "The tabs' rows.",
        pub mcp_servers: InventoryRead => "The MCP servers' read.",
        pub skills: InventoryRead => "The skills' read.",
        pub plugins: InventoryRead => "The plugins' read: Claude's list, or the names when there is none.",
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
                .map(|skill| SkillRow {
                    name: format!("{name}:{skill}"),
                    title: skill.clone(),
                    description: String::new(),
                    source_id: None,
                })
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
    let skills = plugin
        .skills
        .iter()
        .map(|(entry, name)| SkillRow {
            name: format!("{}:{name}", plugin.name),
            title: name.clone(),
            description: String::new(),
            source_id: entry.clone(),
        })
        .collect::<Vec<_>>();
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
    let object = as_object(value, "MCP server")?;
    // Hosts send the switches as strings; the server passes them on as booleans.
    let enabled = match object.get("enabled") {
        None | Some(Value::Null) => None,
        Some(Value::Bool(on)) => Some(*on),
        Some(Value::String(text)) => Some(text == "true"),
        Some(other) => return Err(format!("`enabled` is not a boolean: {other}")),
    };
    Ok(HostMcpServer {
        name: req_str(object, "name")?,
        harness: req_str(object, "harness")?,
        plugin: opt_str(object, "plugin")?,
        source_id: opt_str(object, "source_id")?,
        url_host: opt_str(object, "url_host")?,
        enabled,
        managed: opt_bool_or(object, "managed", false)?,
        locked: opt_bool_or(object, "locked", false)?,
        auth_status: opt_str(object, "auth_status")?,
        sign_in_url: opt_str(object, "sign_in_url")?,
    })
}

type Entries = Vec<(Option<String>, String)>;

fn entries(
    object: &serde_json::Map<String, Value>,
    key: &str,
    names: &str,
) -> Result<(Entries, bool), String> {
    if let Some(entries) = opt_array(object, key)? {
        let list = entries
            .iter()
            .map(|entry| {
                let entry = as_object(entry, key)?;
                Ok((Some(req_str(entry, "id")?), req_str(entry, "name")?))
            })
            .collect::<Result<Vec<_>, String>>()?;
        return Ok((list, true));
    }
    Ok((
        opt_strings(object, names)?
            .into_iter()
            .map(|name| (None, name))
            .collect(),
        false,
    ))
}

fn plugin_from(value: &Value) -> Result<HostPlugin, String> {
    let object = as_object(value, "plugin")?;
    let (skills, has_skill_entries) = entries(object, "skill_entries", "skills")?;
    let (mcp_servers, has_mcp_entries) = entries(object, "mcp_entries", "mcp_servers")?;
    Ok(HostPlugin {
        id: opt_str(object, "id")?,
        name: req_str(object, "name")?,
        marketplace: opt_str(object, "marketplace")?.unwrap_or_default(),
        version: opt_str(object, "version")?,
        description: opt_str(object, "description")?,
        enabled: opt_bool_or(object, "enabled", false)?,
        skills,
        mcp_servers,
        has_skill_entries,
        has_mcp_entries,
        has_hooks: opt_bool_or(object, "has_hooks", false)?,
        has_commands: opt_bool_or(object, "has_commands", false)?,
    })
}

fn list<T>(
    value: &Value,
    path: &str,
    key: &str,
    decode: fn(&Value) -> Result<T, String>,
) -> Result<Vec<T>, SessionError> {
    as_object(value, path)
        .and_then(|object| opt_array(object, key))
        .and_then(|items| items.into_iter().flatten().map(decode).collect())
        .map_err(malformed(path))
}

impl<T: HttpTransport> ClientCore<T> {
    /// `harness`'s MCP servers, skills and plugins on `host_id`, as its Settings page lists them: each read on its own, so one failing leaves the others.
    /// # Errors
    /// [`SessionError::InvalidInput`] for a harness whose inventory isn't listed; `InvalidIdentifier` before any request.
    pub async fn host_harness_inventory(
        &self,
        host_id: &str,
        harness: &str,
    ) -> Result<HostInventory, SessionError> {
        self.host_inventory(host_id, harness, true).await
    }

    /// As [`Self::host_harness_inventory`], with the plugins read from Claude's plugin list when `plugin_list` (Settings, which shows installed but disabled plugins too), else from the `plugin:skill` names and the MCP servers' plugins: only the active ones, as the web's import review shows them.
    /// # Errors
    /// As [`Self::host_harness_inventory`].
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
    /// # Errors
    /// `InvalidIdentifier` before any request; the read errors (409 while the host is offline, 501 from a host too old to list them); [`SessionError::MalformedResponse`].
    pub async fn host_mcp_servers(
        &self,
        host_id: &str,
    ) -> Result<Vec<HostMcpServer>, SessionError> {
        let path = host_path(host_id, "/mcp-servers")?;
        let value = self.get_json(&path, &[]).await;
        self.dispatch();
        list(&value?, &path, "mcp_servers", mcp_server_from)
    }

    /// Turns a row's server on or off for Omnigent sessions of its harness on `host_id` (`PUT /v1/hosts/{id}/mcp-servers/enabled`), as the web's switch; the server as it is now.
    /// # Errors
    /// `InvalidIdentifier` before any request, also for a row without a free switch; `Rejected` for one the host refuses (an organization's, say); the write errors; `DeliveryUncertain` for an unreadable answer.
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
        let mut body = serde_json::Map::new();
        body.insert("harness".into(), Value::String(switch.harness.clone()));
        body.insert("server".into(), Value::String(row.name.clone()));
        put_opt(&mut body, "plugin", row.plugin.clone().map(Value::String));
        put_opt(
            &mut body,
            "source_id",
            row.source_id.clone().map(Value::String),
        );
        body.insert("enabled".into(), Value::Bool(enabled));
        let result = self.write_json("PUT", &path, &Value::Object(body)).await;
        self.dispatch();
        result?
            .get("server")
            .ok_or_else(|| "`server` is missing".to_owned())
            .and_then(mcp_server_from)
            .map_err(|detail| uncertain(format!("unreadable {path} answer: {detail}")))
    }

    /// Claude's plugins on `host_id`; `None` from a host or server too old to list them (404 or 501), whose plugins come from the skill and server names instead.
    /// # Errors
    /// `InvalidIdentifier` before any request; the other read errors; [`SessionError::MalformedResponse`].
    pub async fn host_plugins(
        &self,
        host_id: &str,
    ) -> Result<Option<Vec<HostPlugin>>, SessionError> {
        let path = host_path(host_id, "/plugins")?;
        let value = self.get_json(&path, &[]).await;
        self.dispatch();
        match value {
            Err(SessionError::HttpStatus { status: 404 | 501 }) => Ok(None),
            Err(error) => Err(error),
            Ok(value) => list(&value, &path, "plugins", plugin_from).map(Some),
        }
    }

    /// A skill's contents on `host_id` for `harness` (`plugin:skill` with its `source_id` for a plugin's skill).
    /// # Errors
    /// `InvalidIdentifier` before any request; the read errors (404 where the harness shows none, 501 from an older host); [`SessionError::MalformedResponse`].
    pub async fn host_skill_content(
        &self,
        host_id: &str,
        harness: &str,
        name: &str,
        source_id: Option<&str>,
    ) -> Result<SkillContent, SessionError> {
        validate_identifier(host_id)?;
        validate_identifier(harness)?;
        // Skill names are folder names, a plugin's prefixed with `plugin:`; anything else is
        // refused rather than sent as a path.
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
            let object = as_object(value, &path)?;
            Ok(SkillContent {
                name: req_str(object, "name")?,
                description: opt_str(object, "description")?.unwrap_or_default(),
                content: req_str(object, "content")?,
                truncated: opt_bool_or(object, "truncated", false)?,
            })
        })
        .await
    }
}

#[cfg(test)]
#[path = "harness_inventory_tests.rs"]
mod tests;
