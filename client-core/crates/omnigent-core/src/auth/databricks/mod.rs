//! Databricks workspace OAuth, token management, and org routing.
pub mod attempt;
pub mod bootstrap;
pub mod client;
pub mod config;
pub mod error;
pub mod issuer;
pub mod login;
mod query;
pub mod scope;
#[cfg(test)]
mod test_support;
pub mod token_manager;
pub mod tokens;
pub mod web_context;

pub use attempt::{AuthorizationResponse, OAUTH_SCOPE, OAuthAttempt};
pub use client::OAuthClient;
pub use config::OAuthConfiguration;
pub use error::{DatabricksError, WorkspaceFailure, workspace_error_message};
pub use issuer::OAuthIssuer;
pub use login::LoginManager;
pub use scope::CredentialScope;
pub use token_manager::TokenManager;
pub use tokens::DatabricksTokens;
pub use web_context::{WebContext, WorkspaceSession};
