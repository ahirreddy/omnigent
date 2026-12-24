//! A harness's MCP servers, skills and plugins on a host, for its Settings page. The rules are
//! `omnigent_core::harness_inventory`.

use omnigent_core::harness_inventory::{self as core, McpRow, McpSwitch, PluginRow};
pub use omnigent_core::harness_inventory::{
    InventoryRead as InventoryReadState, SkillContent as SkillContentRecord,
    SkillRow as InventorySkill,
};

use omnigent_core::mcp_tools as mcp;
pub use omnigent_core::mcp_tools::{McpConnection, McpTool};

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::macros::{bidi_struct_from, map_struct, map_vec, session_methods};

/// An MCP server row.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct InventoryMcpServer {
    /// A stable id.
    pub id: String,
    /// The name as the web shows it.
    pub title: String,
    /// Its plugin and URL host.
    pub detail: Option<String>,
    /// Turned off for Omnigent sessions.
    pub is_off: bool,
    /// Its configured name, which the tool probe asks for.
    #[uniffi(default)]
    pub name: String,
    /// The plugin that ships it.
    #[uniffi(default)]
    pub plugin: Option<String>,
    /// The plugin server's id.
    #[uniffi(default)]
    pub source_id: Option<String>,
    /// The harness its Omnigent on/off switch belongs to; `nil` without a switch.
    #[uniffi(default)]
    pub switch_harness: Option<String>,
    /// An organization pins the switch, so it can't change here.
    #[uniffi(default)]
    pub switch_locked: bool,
}

bidi_struct_from! {
    McpRow, InventoryMcpServer {
        same: [id, title, detail, is_off, name, plugin, source_id],
        to_b(row): {
            switch_harness: row.switch.as_ref().map(|switch| switch.harness.clone()),
            switch_locked: row.switch.as_ref().is_some_and(|switch| switch.locked),
        },
        to_a(server): {
            switch: server.switch_harness.map(|harness| McpSwitch {
                harness,
                enabled: !server.is_off,
                locked: server.switch_locked,
            }),
        },
    }
}

/// An MCP tool probe's outcome, or why the host couldn't probe.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum McpToolsRead {
    /// The host probed the server.
    Probed {
        /// The tools.
        tools: Vec<McpTool>,
        /// How the connection went.
        connection: McpConnection,
        /// Only the first 500 are listed.
        truncated: bool,
    },
    /// The server has no probe route.
    RouteMissing,
    /// The host predates the probe.
    HostOutdated,
    /// The host is busy probing other servers.
    Busy,
}

impl From<mcp::McpToolsRead> for McpToolsRead {
    fn from(read: mcp::McpToolsRead) -> Self {
        match read {
            mcp::McpToolsRead::Probed(found) => Self::Probed {
                tools: found.tools,
                connection: found.connection,
                truncated: found.truncated,
            },
            mcp::McpToolsRead::RouteMissing => Self::RouteMissing,
            mcp::McpToolsRead::HostOutdated => Self::HostOutdated,
            mcp::McpToolsRead::Busy => Self::Busy,
        }
    }
}

/// A plugin row, with its page's lists.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct InventoryPlugin {
    /// A stable id.
    pub id: String,
    /// Its name.
    pub name: String,
    /// Version, marketplace, state and counts.
    pub detail: String,
    /// What it does.
    pub description: Option<String>,
    /// Its skills.
    pub skills: Vec<InventorySkill>,
    /// Its MCP servers.
    pub mcp_servers: Vec<InventoryMcpServer>,
    /// Why its skills can't be read; `{host}` stands for the host's name.
    pub skills_notice: Option<String>,
    /// Why its MCP servers can't be inspected; `{host}` stands for the host's name.
    pub mcp_notice: Option<String>,
}

impl From<PluginRow> for InventoryPlugin {
    fn from(row: PluginRow) -> Self {
        map_struct!(row => Self {
            same: [id, name, detail, description, skills, skills_notice, mcp_notice],
            vec_into: [mcp_servers],
        })
    }
}

/// A harness's inventory on a host and how each read went.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct HarnessInventoryRecord {
    /// MCP servers.
    pub mcp_servers: Vec<InventoryMcpServer>,
    /// Skills no plugin ships.
    pub skills: Vec<InventorySkill>,
    /// Plugins.
    pub plugins: Vec<InventoryPlugin>,
    /// The MCP servers' read.
    pub mcp_read: InventoryReadState,
    /// The skills' read.
    pub skills_read: InventoryReadState,
    /// The plugins' read.
    pub plugins_read: InventoryReadState,
}

/// The inventory family of a native harness (`claude`, `codex`, `cursor`, `pi`), or `None`
/// for a harness whose page lists none.
#[must_use]
#[uniffi::export]
pub fn harness_inventory_family(harness: String) -> Option<String> {
    core::inventory_family(&harness).map(str::to_owned)
}

impl From<core::HostInventory> for HarnessInventoryRecord {
    fn from(read: core::HostInventory) -> Self {
        Self {
            mcp_servers: map_vec(read.inventory.mcp_servers),
            skills: read.inventory.skills,
            plugins: map_vec(read.inventory.plugins),
            mcp_read: read.mcp_servers,
            skills_read: read.skills,
            plugins_read: read.plugins,
        }
    }
}

session_methods! {
    /// `harness`'s MCP servers, skills and plugins on `host_id`.
    async fn harness_catalog(host_id: String, harness: String) -> HarnessInventoryRecord
        => into |s| s.host_harness_inventory(&host_id, &harness);
    /// Asks `host_id` to connect to `harness`'s MCP server `server` and list its tools.
    async fn mcp_server_tools(
        host_id: String,
        harness: String,
        server: String,
        plugin: Option<String>,
        source_id: Option<String>,
    ) -> McpToolsRead
        => into |s| s.mcp_server_tools(&host_id, &harness, &server, plugin.as_deref(), source_id.as_deref());
    /// A skill's contents on `host_id` for `harness`.
    async fn harness_skill_content(
        host_id: String,
        harness: String,
        name: String,
        source_id: Option<String>,
    ) -> SkillContentRecord
        => |s| s.host_skill_content(&host_id, &harness, &name, source_id.as_deref());
}

#[uniffi::export]
impl ClientCore {
    /// Turns `server` on or off for Omnigent sessions on `host_id`; whether it is on now.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` for a server without a free switch,
    /// `Rejected` for one the host refuses, and the write errors.
    pub async fn set_mcp_server_enabled(
        &self,
        host_id: String,
        server: InventoryMcpServer,
        enabled: bool,
    ) -> Result<bool, CoreError> {
        self.sessions()
            .set_host_mcp_server_enabled(&host_id, &server.into(), enabled)
            .await
            .map(|server| server.enabled != Some(false))
            .map_err(CoreError::from)
    }
}
