//! Adding default policies from the policy registry and inviting members
//! (`omnigent_core::policy_registry`).

use std::collections::{BTreeMap, HashMap};

use omnigent_core::policy_registry as core;
pub use omnigent_core::policy_registry::{MemberInvite, PolicyParam, PolicyParamKind};

use crate::client::ClientCore;
use crate::macros::{bidi_struct_from, session_methods};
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

bidi_struct_from!(core::PolicyRegistryEntry, PolicyRegistryEntry {
    same: [handler, name, description, is_factory, params],
    pre_b(entry): { suggested_name: core::suggested_policy_name(entry) },
});

session_methods! {
    /// The built-in policy handlers.
    async fn policy_registry() -> Vec<PolicyRegistryEntry>
        => vec |s| s.policy_registry();
    /// Adds `entry` as a default policy named `name`, with the form's parameter `values`.
    async fn add_default_policy(
        entry: PolicyRegistryEntry,
        name: String,
        values: HashMap<String, String>,
    ) -> DefaultPolicyRecord
        => |s| async move {
            let values: BTreeMap<String, String> = values.into_iter().collect();
            s.add_default_policy(&entry.into(), &name, &values).await
        };
    /// Mints a single-use invite link for a new account (admins on accounts servers).
    async fn invite_member(is_admin: bool) -> MemberInvite
        => |s| s.invite_member(is_admin);
}
