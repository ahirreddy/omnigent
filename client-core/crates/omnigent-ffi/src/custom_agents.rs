//! Custom agents: the create form, installing a bundle, and the Settings list, configuration
//! edits and removal. The rules are `omnigent_core::custom_agents`'s; the REST calls are the
//! core client's.

use omnigent_core::custom_agents as core;
pub use omnigent_core::custom_agents::{
    AgentConfig, AgentConfigEdit, AgentMcpServer, AgentRemoval, CredentialAction, CredentialEdit,
    McpServerEdit,
};

use crate::client::ClientCore;
use crate::errors::CoreError;

/// A harness a custom agent can run on.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct AgentHarnessChoice {
    /// Harness id.
    pub id: String,
    /// Label.
    pub label: String,
}

/// The harnesses a custom agent can run on, in menu order.
#[must_use]
#[uniffi::export]
pub fn agent_harness_choices() -> Vec<AgentHarnessChoice> {
    core::AGENT_HARNESSES
        .iter()
        .map(|(id, label)| AgentHarnessChoice {
            id: (*id).to_owned(),
            label: (*label).to_owned(),
        })
        .collect()
}

/// How an MCP server in the create form runs.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum McpTransport {
    /// A local subprocess.
    Stdio,
    /// An HTTP endpoint.
    Http,
}

/// An MCP server row in the create form, as typed.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct McpServerForm {
    /// Tool name.
    pub name: String,
    /// Transport.
    pub transport: McpTransport,
    /// Executable (stdio).
    pub command: String,
    /// Space-separated arguments (stdio).
    pub arguments: String,
    /// `KEY=VALUE` lines (stdio).
    pub environment: String,
    /// Endpoint (http).
    pub url: String,
    /// `Name: value` lines (http).
    pub headers: String,
}

/// The create form, as typed.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct AgentDraft {
    /// Name.
    pub name: String,
    /// Description.
    pub description: String,
    /// Instructions.
    pub instructions: String,
    /// Harness id.
    pub harness: String,
    /// Model.
    pub model: String,
    /// MCP servers.
    pub mcp_servers: Vec<McpServerForm>,
}

impl From<AgentDraft> for core::AgentDraft {
    fn from(draft: AgentDraft) -> Self {
        Self {
            name: draft.name,
            description: draft.description,
            instructions: draft.instructions,
            harness: draft.harness,
            model: draft.model,
            mcp_servers: draft
                .mcp_servers
                .into_iter()
                .map(|server| match server.transport {
                    McpTransport::Stdio => core::McpServerDraft::Stdio {
                        name: server.name,
                        command: server.command,
                        args: server
                            .arguments
                            .split_whitespace()
                            .map(str::to_owned)
                            .collect(),
                        env: core::key_value_lines(&server.environment),
                    },
                    McpTransport::Http => core::McpServerDraft::Http {
                        name: server.name,
                        url: server.url,
                        headers: core::key_value_lines(&server.headers),
                    },
                })
                .collect(),
        }
    }
}

/// Why `draft` cannot be saved, or `None` when it can.
#[must_use]
#[uniffi::export]
pub fn agent_draft_problem(draft: AgentDraft) -> Option<String> {
    core::AgentDraft::from(draft).problem()
}

/// An agent in Settings.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ManagedAgent {
    /// Agent id.
    pub id: String,
    /// Name.
    pub name: String,
    /// Description.
    pub description: Option<String>,
    /// Harness id.
    pub harness: Option<String>,
    /// Harness label.
    pub harness_label: String,
    /// Created, in seconds.
    pub created_at: Option<u64>,
    /// Last edited, in seconds.
    pub updated_at: Option<u64>,
    /// A server built-in.
    pub builtin: bool,
}

impl From<core::ManagedAgent> for ManagedAgent {
    fn from(agent: core::ManagedAgent) -> Self {
        Self {
            harness_label: agent.harness_label(),
            id: agent.id,
            name: agent.name,
            description: agent.description,
            harness: agent.harness,
            created_at: agent.created_at,
            updated_at: agent.updated_at,
            builtin: agent.builtin,
        }
    }
}

/// A session created with an unsaved custom agent, and its start on the host.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BundledSession {
    /// The creation acknowledgement.
    pub receipt: crate::creation::CreationReceipt,
    /// The start on the host; a failure leaves the session created.
    pub launch: crate::fork::RunnerLaunch,
}

impl ClientCore {
    pub(crate) fn multipart_boundary(&self) -> Result<String, CoreError> {
        let bytes = omnigent_core::auth::EntropySource::random_bytes(self.inner.entropy()?, 16)
            .map_err(CoreError::from)?;
        Ok(format!(
            "omnigent-{}",
            omnigent_core::auth::pkce::base64url(&bytes)
        ))
    }

    /// A fresh 32-hex id, in the shape the server mints sandbox host ids.
    pub(crate) fn random_host_id(&self) -> Result<String, CoreError> {
        let bytes = omnigent_core::auth::EntropySource::random_bytes(self.inner.entropy()?, 16)
            .map_err(CoreError::from)?;
        Ok(bytes
            .iter()
            .flat_map(|byte| [byte >> 4, byte & 0xf])
            .filter_map(|nibble| char::from_digit(u32::from(nibble), 16))
            .collect())
    }
}

#[uniffi::export]
impl ClientCore {
    /// The server's agents (`mine` false) or the caller's own (`mine` true).
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors, `MalformedResponse` and `InvalidPagination`.
    pub async fn managed_agents(&self, mine: bool) -> Result<Vec<ManagedAgent>, CoreError> {
        self.sessions()
            .managed_agents(mine)
            .await
            .map(|agents| agents.into_iter().map(Into::into).collect())
            .map_err(CoreError::from)
    }

    /// Builds `draft`'s bundle and installs it as the caller's agent (replacing one with the
    /// same name). Never retried.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidInput` for a draft that cannot be saved, and the write
    /// errors (`Rejected` with the server's reason).
    pub async fn install_agent(&self, draft: AgentDraft) -> Result<ManagedAgent, CoreError> {
        let draft = core::AgentDraft::from(draft);
        if let Some(reason) = draft.problem() {
            return Err(omnigent_core::SessionError::InvalidInput { reason }.into());
        }
        let boundary = self.multipart_boundary()?;
        self.sessions()
            .install_agent_bundle(&draft.bundle(), "agent.tar.gz", &boundary)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// Creates a session running the unsaved custom agent `draft`, uploaded with the session
    /// (no `agent_install` needed), then starts it on `selection`'s host in its workspace and
    /// worktree. Never retried; a failed start is `RunnerLaunch::Failed` and the session exists.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidInput` for a draft that cannot be saved; kind `Creation`
    /// for an unusable host, workspace or branch (nothing sent), a rejection, or an uncertain
    /// outcome.
    pub async fn create_session_with_agent(
        &self,
        draft: AgentDraft,
        selection: crate::creation::CreationSelection,
        title: String,
    ) -> Result<BundledSession, CoreError> {
        let boundary = self.multipart_boundary()?;
        let created = self
            .sessions()
            .create_session_with_agent(&draft.into(), &selection, &title, &boundary)
            .await
            .map_err(CoreError::from)?;
        Ok(BundledSession {
            receipt: created.receipt.into(),
            launch: created.launch.into(),
        })
    }

    /// Installs a `.tar.gz` bundle the user picked. Never retried.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidInput` before any request, and the write errors.
    pub async fn install_agent_bundle(
        &self,
        bundle: Vec<u8>,
        filename: String,
    ) -> Result<ManagedAgent, CoreError> {
        let boundary = self.multipart_boundary()?;
        self.sessions()
            .install_agent_bundle(&bundle, &filename, &boundary)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// The caller's agent `agent_id`'s configuration.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors and `MalformedResponse`.
    pub async fn agent_config(&self, agent_id: String) -> Result<AgentConfig, CoreError> {
        self.sessions()
            .agent_config(&agent_id)
            .await
            .map_err(CoreError::from)
    }

    /// Saves `edit` over `current`, sending only what changed and `current`'s revision. With
    /// nothing changed, returns `current` without a request. Never retried.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidInput` for a blank model or harness, and the write errors
    /// (`Rejected` 412 when the agent changed since it was read).
    pub async fn update_agent_config(
        &self,
        current: AgentConfig,
        edit: AgentConfigEdit,
    ) -> Result<AgentConfig, CoreError> {
        let patch = core::config_patch(&current, &edit)
            .map_err(|reason| omnigent_core::SessionError::InvalidInput { reason })?;
        if patch.as_object().is_some_and(serde_json::Map::is_empty) {
            return Ok(current);
        }
        self.sessions()
            .update_agent_config(&current.id, current.etag.as_deref(), &patch)
            .await
            .map_err(CoreError::from)
    }

    /// Removes the caller's agent `agent_id`; without `force`, one still in use is kept.
    /// Never retried.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` before any request, and the write errors.
    pub async fn remove_agent(
        &self,
        agent_id: String,
        force: bool,
    ) -> Result<AgentRemoval, CoreError> {
        self.sessions()
            .remove_agent(&agent_id, force)
            .await
            .map_err(CoreError::from)
    }
}
