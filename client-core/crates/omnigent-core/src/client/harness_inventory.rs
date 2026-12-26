//! A harness's host MCP servers and import-review inventory.

use std::collections::BTreeSet;

use serde_json::Value;

use super::SessionError;
use super::json::Obj;
use super::requests::{host_path, invalid_input, validate_identifier};
use crate::slash::Skill;

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
    pub enum InventoryRead { Loaded, Failed, Unsupported }
}
client_records! {
    [Clone, PartialEq, Eq] pub struct HostMcpServer {
        name: String, harness: String, plugin: Option<String>, url_host: Option<String>,
        managed: bool, auth_status: Option<String>, sign_in_url: Option<String>,
    }
    [Clone, PartialEq, Eq, Default] pub struct HarnessInventory {
        mcp_servers: Vec<String>, skills: Vec<String>, plugins: Vec<String>,
    }
    [Clone, PartialEq, Eq] pub struct HostInventory {
        inventory: HarnessInventory, mcp_servers: InventoryRead, skills: InventoryRead, plugins: InventoryRead,
    }
}
const fn read_state<V>(result: &Result<V, SessionError>) -> InventoryRead {
    match result {
        Ok(_) => InventoryRead::Loaded,
        Err(SessionError::HttpStatus { status: 501 }) => InventoryRead::Unsupported,
        Err(_) => InventoryRead::Failed,
    }
}
fns! {
    #[must_use] pub fn inventory_family(harness: &str) -> Option<&'static str> => crate::macros::str_table! { harness;
        "claude-native" => "claude", "codex-native" => "codex", "cursor-native" => "cursor", "pi-native" => "pi",
    };
    #[must_use] pub fn mcp_server_display_name(name: &str) -> String => {
        const BRANDS: [&str; 12] = [
            "GitHub", "GitLab", "Linear", "Slack", "Jira", "Confluence",
            "Notion", "Figma", "Sentry", "PagerDuty", "Glean", "Databricks",
        ];
        BRANDS.iter().find(|b| b.eq_ignore_ascii_case(name.trim()))
            .map_or_else(|| name.to_lowercase(), |b| (*b).to_owned())
    };
    #[must_use] pub fn harness_inventory(family: &str, servers: &[HostMcpServer], skills: &[Skill]) -> HarnessInventory => {
        let servers: Vec<&HostMcpServer> = servers.iter().filter(|s| s.harness == family).collect();
        let mut plugin_names = BTreeSet::new();
        let mut plain = Vec::new();
        for skill in skills {
            match skill.name.split_once(':').filter(|(p, _)| !p.is_empty()) {
                Some((plugin, _)) => { plugin_names.insert(plugin.to_owned()); }
                None => plain.push(skill.name.clone()),
            }
        }
        let mut plugins: Vec<String> = plugin_names.into_iter().collect();
        for s in &servers {
            if let Some(p) = &s.plugin && !plugins.contains(p) { plugins.push(p.clone()); }
        }
        HarnessInventory {
            mcp_servers: servers.iter().map(|s| mcp_server_display_name(&s.name)).collect(),
            skills: plain,
            plugins,
        }
    };
    fn mcp_server_from(value: &Value) -> Result<HostMcpServer, String> => {
        let obj = Obj::of(value, "MCP server")?;
        decode_obj! { obj => HostMcpServer {
            name: req_str, harness: req_str, plugin: str, url_host: str,
            managed: bool, auth_status: str, sign_in_url: str,
        }}
    };
}
client_methods! {
    pub async fn host_inventory(&self, host_id: &str, harness: &str) -> HostInventory => {
        let family = inventory_family(harness)
            .ok_or_else(|| invalid_input(format!("{harness} lists no MCP servers, skills or plugins.")))?;
        validate_identifier(host_id)?;
        let servers = self.host_mcp_servers(host_id).await;
        let skills = self.host_skills(host_id, harness, "~", None).await;
        let plugins_read = if servers.is_err() && skills.is_err() {
            InventoryRead::Failed
        } else {
            InventoryRead::Loaded
        };
        let inventory = harness_inventory(
            family,
            servers.as_deref().unwrap_or_default(),
            skills.as_ref().map(|c| c.skills.as_slice()).unwrap_or_default(),
        );
        Ok(HostInventory { mcp_servers: read_state(&servers), skills: read_state(&skills), plugins: plugins_read, inventory })
    };
    pub async fn host_mcp_servers(&self, host_id: &str) -> Vec<HostMcpServer> =>
        self.get_list_opt(&host_path(host_id, "/mcp-servers")?, &[], "mcp_servers", mcp_server_from).await;
}

#[cfg(test)]
#[path = "harness_inventory_tests.rs"]
mod tests;
