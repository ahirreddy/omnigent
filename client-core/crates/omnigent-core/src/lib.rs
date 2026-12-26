//! Sans-IO Omnigent client core.

#![cfg_attr(not(feature = "uniffi"), forbid(unsafe_code))]
#![cfg_attr(
    feature = "uniffi",
    allow(
        clippy::multiple_crate_versions,
        reason = "uniffi 0.32 depends on both syn 2 and syn 3; not fixable from this workspace"
    )
)]

pub mod attachments;
pub mod auth;
mod client;
pub mod config;
pub mod creation;
pub mod custom_agents;
pub mod decisions;
pub mod deeplink;
pub mod demo;
mod discovery;
mod error;
pub mod extensions;
pub mod failure_copy;
pub mod harness_accounts;
pub mod harness_setup;
pub mod http;
pub mod intents;
pub mod ledger;
mod macros;
pub mod markdown_preview;
pub mod mentions;
pub mod message_cache;
pub mod nested_creation;
pub mod notifications;
pub mod read_state;
pub mod realtime;
pub mod reconcile;
pub mod recovery;
pub mod reducer;
pub mod remote_browser;
pub mod reply_draft;
pub mod sandbox;
pub mod sandbox_state;
pub mod server_url;
pub mod session_attention;
pub mod session_environment;
pub mod session_families;
pub mod session_index;
pub mod session_journal;
pub mod session_query;
pub mod shell_input;
pub mod slash;
pub mod sse;
pub mod terminal;
#[cfg(test)]
pub(crate) mod testing;
pub mod workflows;
pub mod workspace;
pub mod workspace_store;

pub use client::{
    ClientCore, ClientEvent, ClientListener, CoreConfig, SLICE_KEY_HEADER, SLICE_KEY_QUERY,
    SessionError, SubscriptionId, agent_costs, agent_info, agent_tree, automations, branding,
    browser, browser_target, comments, configure, create, events, execution_logs, extension_reads,
    fork, gadgets, harness_inventory, host_switch, import_review, inbox, inbox_items, items,
    mcp_tools, paired_workspace, pin_order, policy_registry, proactive_agent, project_repository,
    project_settings, projects, pull_request_detail, pull_request_publication, pull_requests,
    rewind, server_admin, session_mcp, session_search, session_tools, sessions, share,
    sidebar_snapshot, stream_log, user_settings,
};
pub use discovery::{ServerDiscovery, discovery_from_response, manifest_request};
pub use error::CoreError;
pub use omnigent_protocol::AuthMode;

#[cfg(feature = "uniffi")]
uniffi::setup_scaffolding!();
