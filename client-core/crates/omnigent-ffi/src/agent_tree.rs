//! The Agents panel's spawn tree: the top-level session and its sub-agents, each with where it
//! stands.
//!
//! The rules are `omnigent_core::agent_tree`'s.

use omnigent_core::agent_tree as core;
pub use omnigent_core::agent_tree::{AgentActivity, AgentRole};

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::macros::{map_struct, session_methods};

/// One agent in the tree.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct AgentNode {
    /// Its session.
    pub session_id: String,
    /// The agent it runs under; `None` for the root.
    pub parent_id: Option<String>,
    /// Levels below the root: 0 for the root.
    pub depth: u32,
    /// Its name.
    pub name: String,
    /// What it does, for its icon.
    pub role: AgentRole,
    /// Where it stands.
    pub activity: AgentActivity,
    /// "Working", "Needs you", or a task status as reported.
    pub status_label: String,
    /// The first line of the error behind a failure or disconnect.
    pub status_detail: Option<String>,
    /// Finished or idle: shown dimmed so live agents stand out.
    pub is_settled: bool,
    /// Its latest message, one line.
    pub preview: Option<String>,
    /// The model smart routing picked for it.
    pub routed_model: Option<String>,
    /// Sub-agents listed under it.
    pub child_count: u32,
    /// A side chat (Codex's `/side` fork) rather than a sub-agent; never the root.
    #[uniffi(default)]
    pub is_side_chat: bool,
    /// The harness reported for this session, if known.
    #[uniffi(default = None)]
    pub harness: Option<String>,
}

impl From<core::AgentNode> for AgentNode {
    fn from(node: core::AgentNode) -> Self {
        let is_settled = node.status.activity.is_settled();
        map_struct!(node => Self {
            same: [
                session_id, parent_id, depth, name, role, preview, routed_model, child_count,
                is_side_chat, harness,
            ],
            set: {
                activity: node.status.activity,
                status_label: node.status.label,
                status_detail: node.status.detail,
                is_settled: is_settled,
            },
        })
    }
}

/// The spawn tree: the root first, then each agent followed by its own sub-agents.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct AgentTree {
    /// The top-level session.
    pub root_id: String,
    /// Every agent, depth first.
    pub nodes: Vec<AgentNode>,
}

impl From<core::AgentTree> for AgentTree {
    fn from(tree: core::AgentTree) -> Self {
        map_struct!(tree => Self { same: [root_id], vec_into: [nodes] })
    }
}

/// One agent's cost tag.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct AgentCostTag {
    /// The agent's session.
    pub id: String,
    /// `$0.42`, `<$0.01`, or `~$0.10` for an estimate.
    pub label: String,
}

session_methods! {
    /// The spawn tree `session_id` belongs to, from its top-level session.
    async fn agent_tree(session_id: String) -> AgentTree
        => into |s| s.agent_tree(&session_id);
}

#[uniffi::export]
impl ClientCore {
    /// The cost tags of `session_id` and every agent under it, in tree order; agents with no
    /// known cost are left out. `None` when the server has no agent costs to read.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors and `MalformedResponse`.
    pub async fn agent_cost_tags(
        &self,
        session_id: String,
    ) -> Result<Option<Vec<AgentCostTag>>, CoreError> {
        let costs = self
            .sessions()
            .agent_costs(&session_id)
            .await
            .map_err(CoreError::from)?;
        Ok(costs.map(|costs| {
            costs
                .into_iter()
                .filter_map(|cost| {
                    cost.label()
                        .map(|label| AgentCostTag { id: cost.id, label })
                })
                .collect()
        }))
    }
}
