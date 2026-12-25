//! An MCP server's tools as its host probes them, for the harness page's MCP rows.

use serde_json::{Map, Value, json};

use super::json::{
    as_object, opt_bool_or, opt_objects, opt_str, opt_str_trimmed, put_opt, req_str,
};
use super::requests::{malformed, validate_identifier};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::{pub_enums, pub_structs};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum McpConnection => "How the host's connection to the MCP server went." {
        Connected => "It answered with its tools.",
        NeedsAuth => "It needs a sign-in the harness's credentials can't stand in for.",
        Unreachable => "It couldn't be reached.",
        Timeout => "It didn't answer in time.",
        Unsupported => "Its configuration can't be probed from the host.",
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct McpTool => "One tool an MCP server offers." {
        pub name: String => "Its name.",
        pub description: Option<String> => "What it does.",
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct McpServerTools => "What the probe found." {
        pub tools: Vec<McpTool> => "The tools, in the server's order.",
        pub connection: McpConnection => "How the connection went.",
        pub truncated: bool => "The host listed only the first 500.",
    }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum McpToolsRead => "The probe's outcome, or why the host couldn't probe." {
        Probed(McpServerTools) => "The host probed the server.",
        RouteMissing => "The server has no probe route (`404`): rows stay static.",
        HostOutdated => "The host predates the probe (`501`).",
        Busy => "The host is busy probing other servers (`503`).",
    }
}

impl McpServerTools {
    /// Decodes the probe's answer.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, "MCP tools")?;
        let connection = match opt_str(object, "connection")?.as_deref() {
            Some("connected") => McpConnection::Connected,
            Some("needs_auth") => McpConnection::NeedsAuth,
            Some("timeout") => McpConnection::Timeout,
            Some("unsupported") => McpConnection::Unsupported,
            _ => McpConnection::Unreachable,
        };
        let tools = opt_objects(object, "tools")?
            .into_iter()
            .map(|tool| {
                Ok(McpTool {
                    name: req_str(tool, "name")?,
                    description: opt_str_trimmed(tool, "description")?,
                })
            })
            .collect::<Result<Vec<_>, String>>()?;
        Ok(Self {
            tools,
            connection,
            truncated: opt_bool_or(object, "truncated", false)?,
        })
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Asks `host_id` to connect to `harness`'s MCP server `server` (shipped by `plugin`, with the plugin entry `source_id`) and list its tools.
    /// # Errors
    /// [`SessionError::InvalidIdentifier`], the read errors and `MalformedResponse`.
    pub async fn mcp_server_tools(
        &self,
        host_id: &str,
        harness: &str,
        server: &str,
        plugin: Option<&str>,
        source_id: Option<&str>,
    ) -> Result<McpToolsRead, SessionError> {
        validate_identifier(host_id)?;
        let path = format!("/v1/hosts/{host_id}/mcp-servers/tools");
        let mut body = Map::new();
        body.insert("harness".to_owned(), json!(harness));
        body.insert("server".to_owned(), json!(server));
        put_opt(&mut body, "plugin", plugin.map(|v| json!(v)));
        put_opt(&mut body, "source_id", source_id.map(|v| json!(v)));
        let prepared = self.prepare("POST", &path, &[], Some(&Value::Object(body)))?;
        let result = self.read(prepared).await;
        self.dispatch();
        match result {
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
