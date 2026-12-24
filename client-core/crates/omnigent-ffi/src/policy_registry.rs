//! Adding default policies from the policy registry and inviting members
//! (`omnigent_core::policy_registry`).

use std::collections::{BTreeMap, HashMap};

use omnigent_core::policy_registry as core;
pub use omnigent_core::policy_registry::{MemberInvite, PolicyParam, PolicyParamKind};

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::server_admin::DefaultPolicyRecord;

/// A built-in policy handler.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct PolicyRegistryEntry {
    /// The handler path, which identifies it.
    pub handler: String,
    /// Display name.
    pub name: String,
    /// What it does.
    pub description: String,
    /// Takes parameters.
    pub is_factory: bool,
    /// The parameters, by name.
    pub params: Vec<PolicyParam>,
    /// The name the add form suggests.
    pub suggested_name: String,
}

impl From<core::PolicyRegistryEntry> for PolicyRegistryEntry {
    fn from(entry: core::PolicyRegistryEntry) -> Self {
        let suggested_name = core::suggested_policy_name(&entry);
        Self {
            handler: entry.handler,
            name: entry.name,
            description: entry.description,
            is_factory: entry.is_factory,
            params: entry.params,
            suggested_name,
        }
    }
}

impl From<PolicyRegistryEntry> for core::PolicyRegistryEntry {
    fn from(entry: PolicyRegistryEntry) -> Self {
        Self {
            handler: entry.handler,
            name: entry.name,
            description: entry.description,
            is_factory: entry.is_factory,
            params: entry.params,
        }
    }
}

#[uniffi::export]
impl ClientCore {
    /// The built-in policy handlers.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors.
    pub async fn policy_registry(&self) -> Result<Vec<PolicyRegistryEntry>, CoreError> {
        self.sessions()
            .policy_registry()
            .await
            .map(|entries| entries.into_iter().map(Into::into).collect())
            .map_err(CoreError::from)
    }

    /// Adds `entry` as a default policy named `name`, with the form's parameter `values`.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `Rejected` for an empty name or a value of the wrong kind; the
    /// write errors.
    pub async fn add_default_policy(
        &self,
        entry: PolicyRegistryEntry,
        name: String,
        values: HashMap<String, String>,
    ) -> Result<DefaultPolicyRecord, CoreError> {
        let values: BTreeMap<String, String> = values.into_iter().collect();
        self.sessions()
            .add_default_policy(&entry.into(), &name, &values)
            .await
            .map_err(CoreError::from)
    }

    /// Mints a single-use invite link for a new account (admins on accounts servers).
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `Forbidden` for a non-admin; the write errors.
    pub async fn invite_member(&self, is_admin: bool) -> Result<MemberInvite, CoreError> {
        self.sessions()
            .invite_member(is_admin)
            .await
            .map_err(CoreError::from)
    }
}
