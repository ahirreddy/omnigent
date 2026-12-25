//! An MCP server's tools as its host probes them, for the harness page's MCP rows.

use serde_json::Value;

use super::json::Obj;
use super::requests::{host_path, malformed};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum McpConnection => "MCP server probe connection outcome." {
        Connected, NeedsAuth, Unreachable, Timeout, Unsupported,
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct McpTool => "One tool an MCP server offers." {
        pub name: String, pub description: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct McpServerTools => "MCP server probe result." {
        pub tools: Vec<McpTool>, pub connection: McpConnection, pub truncated: bool,
    }
}

client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum McpToolsRead => "Outcome of probing an MCP server's tools." {
        Probed(McpServerTools), RouteMissing, HostOutdated, Busy,
    }
}

impl McpServerTools {
    /// Decodes the probe's answer.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let obj = Obj::of(value, "MCP tools")?;
        let connection = match obj.str("connection")?.as_deref() {
            Some("connected") => McpConnection::Connected,
            Some("needs_auth") => McpConnection::NeedsAuth,
            Some("timeout") => McpConnection::Timeout,
            Some("unsupported") => McpConnection::Unsupported,
            _ => McpConnection::Unreachable,
        };
        decode_obj! { obj => Self {
            tools: map_objs("tools", |t| decode_obj! { t => McpTool { name: req_str, description: trimmed } }),
            = connection, truncated: bool,
        }}
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Asks `host_id` to connect to `harness`'s MCP server `server` (shipped by `plugin`, with the plugin entry `source_id`) and list its tools.
    pub async fn mcp_server_tools(
        &self,
        host_id: &str,
        harness: &str,
        server: &str,
        plugin: Option<&str>,
        source_id: Option<&str>,
    ) -> Result<McpToolsRead, SessionError> {
        let path = host_path(host_id, "/mcp-servers/tools")?;
        let body = json_map!(
            "harness" => harness, "server" => server;
            "plugin" => plugin, "source_id" => source_id,
        );
        match dispatch!(
            self,
            self.read(self.prepare("POST", &path, &[], Some(&body))?)
                .await
        ) {
            Ok(response) => serde_json::from_slice::<Value>(&response.body)
                .map_err(|error| error.to_string())
                .and_then(|value| McpServerTools::from_value(&value))
                .map(McpToolsRead::Probed)
                .map_err(malformed(&path)),
            Err(SessionError::HttpStatus { status: 404 }) => Ok(McpToolsRead::RouteMissing),
            Err(SessionError::HttpStatus { status: 501 }) => Ok(McpToolsRead::HostOutdated),
            Err(SessionError::HttpStatus { status: 503 }) => Ok(McpToolsRead::Busy),
            Err(error) => Err(error),
        }
    }
}
