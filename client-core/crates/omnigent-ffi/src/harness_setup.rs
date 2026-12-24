//! Harness setup: the checklist, installs, credentials and the Settings inventory.
//!
//! The rules are `omnigent_core::harness_setup`'s; the REST calls are the core client's.

use std::collections::BTreeMap;

use omnigent_core::harness_setup as core;
pub use omnigent_core::harness_setup::{
    CredentialInput as HarnessCredentialInput, DetectedCredential, HarnessAvailability,
    HarnessDefinition, ResolvedSetupStep, SetupStep, SetupStepControl, SetupStepStatus,
};

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::harness_accounts::{
    GatewayInferenceEntry, HarnessAccountEntry, account_entries, account_map, gateway_entries,
};
use crate::macros::{bidi_struct_from, session_methods};

/// One harness's availability on a host.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct HarnessAvailabilityEntry {
    /// The harness id as the host reported it.
    pub harness: String,
    /// Its availability.
    pub availability: HarnessAvailability,
}

pub(crate) fn entries(map: BTreeMap<String, HarnessAvailability>) -> Vec<HarnessAvailabilityEntry> {
    map.into_iter()
        .map(|(harness, availability)| HarnessAvailabilityEntry {
            harness,
            availability,
        })
        .collect()
}

/// A host for setup.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SetupHost {
    /// Host id.
    pub host_id: String,
    /// Display name.
    pub name: String,
    /// `online`, `offline`, ...
    pub status: String,
    /// Set for managed sandbox hosts.
    pub sandbox_provider: Option<String>,
    /// Per-harness availability; `None` when not reported.
    pub harnesses: Option<Vec<HarnessAvailabilityEntry>>,
    /// The accounts harnesses are signed in with; `None` when not reported.
    #[uniffi(default)]
    pub accounts: Option<Vec<HarnessAccountEntry>>,
    /// Harnesses whose inference goes through a gateway; `None` when not reported.
    #[uniffi(default)]
    pub gateway_inference: Option<Vec<GatewayInferenceEntry>>,
    /// The host signs harnesses in and out from the app.
    #[uniffi(default)]
    pub login_supported: bool,
    /// The host probes its harness accounts on request.
    #[uniffi(default)]
    pub accounts_supported: bool,
}

/// The setup features, the harnesses' steps and the hosts (online first).
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct HarnessSetupCatalog {
    /// The server installs harnesses and writes credentials.
    pub harness_install: bool,
    /// The ids the install route accepts.
    pub installable_harnesses: Vec<String>,
    /// Harnesses and their steps.
    pub harnesses: Vec<HarnessDefinition>,
    /// Hosts, online first.
    pub hosts: Vec<SetupHost>,
}

bidi_struct_from! {
    core::HarnessSetupCatalog, HarnessSetupCatalog {
        same: [harnesses],
        vec_into: [hosts],
        to_b(catalog): {
            harness_install: catalog.features.harness_install,
            installable_harnesses: catalog.features.installable_harnesses,
        },
        to_a(catalog): {
            features: core::SetupFeatures {
                harness_install: catalog.harness_install,
                installable_harnesses: catalog.installable_harnesses,
            },
        },
    }
}

bidi_struct_from! {
    core::SetupHost, SetupHost {
        same: [host_id, name, status, sandbox_provider, login_supported, accounts_supported],
        to_b(host): {
            harnesses: host.harnesses.map(entries),
            accounts: host.accounts.map(account_entries),
            gateway_inference: host.gateway_inference.map(gateway_entries),
        },
        to_a(host): {
            harnesses: host.harnesses.map(|items| {
                items.into_iter().map(|e| (e.harness, e.availability)).collect()
            }),
            accounts: host.accounts.map(account_map),
            gateway_inference: host.gateway_inference.map(|items| {
                items.into_iter().map(|e| (e.harness, e.enabled)).collect()
            }),
        },
    }
}

/// The setup sheet for a harness on a host.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct HarnessSetupPlan {
    /// The harness id.
    pub harness: String,
    /// The harness display label.
    pub label: String,
    /// The host's name, when known.
    pub host_name: Option<String>,
    /// Steps.
    pub steps: Vec<ResolvedSetupStep>,
    /// Every step is done.
    pub all_done: bool,
    /// Nothing can be done here: say to run `omni setup` on the host.
    pub needs_omni_setup: bool,
}

/// The setup sheet for `harness` on `host_id` from `catalog`.
#[must_use]
#[uniffi::export]
pub fn harness_setup_plan(
    catalog: HarnessSetupCatalog,
    harness: String,
    host_id: String,
) -> HarnessSetupPlan {
    let catalog = core::HarnessSetupCatalog::from(catalog);
    let host = catalog.host(&host_id);
    let definition = catalog.definition(&harness);
    let plan = core::setup_plan(definition, &harness, host, &catalog.features);
    HarnessSetupPlan {
        label: definition.map_or_else(
            || omnigent_core::config::session::harness_label(Some(&harness)),
            |definition| definition.label.clone(),
        ),
        host_name: host.map(|host| host.name.clone()),
        harness: plan.harness,
        all_done: plan.all_done,
        needs_omni_setup: plan.needs_omni_setup,
        steps: plan.steps,
    }
}

/// `catalog` with `host_id`'s readiness replaced by an install or credential acknowledgement.
#[must_use]
#[uniffi::export]
pub fn harness_setup_catalog_applying(
    catalog: HarnessSetupCatalog,
    host_id: String,
    harnesses: Vec<HarnessAvailabilityEntry>,
) -> HarnessSetupCatalog {
    let mut catalog = catalog;
    if let Some(host) = catalog
        .hosts
        .iter_mut()
        .find(|host| host.host_id == host_id)
    {
        host.harnesses = Some(harnesses);
    }
    catalog
}

/// One harness row in Settings.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct HarnessInventoryRow {
    /// The native harness id.
    pub harness: String,
    /// Display name.
    pub name: String,
    /// One line.
    pub description: String,
    /// Ready on the host.
    pub ready: bool,
    /// Status line; `None` when the host does not report it.
    pub status: Option<String>,
    /// Not ready: offer Set Up.
    pub needs_setup: bool,
}

/// The Settings harness list for `host_id` (every harness; unreported ones neutral).
#[must_use]
#[uniffi::export]
pub fn harness_inventory(
    catalog: HarnessSetupCatalog,
    host_id: String,
) -> Vec<HarnessInventoryRow> {
    let host = catalog
        .hosts
        .into_iter()
        .find(|host| host.host_id == host_id)
        .map(core::SetupHost::from);
    core::inventory(host.as_ref())
        .into_iter()
        .map(|row| HarnessInventoryRow {
            harness: row.harness.harness.to_owned(),
            name: row.harness.name.to_owned(),
            description: row.harness.description.to_owned(),
            ready: row.ready,
            status: row.status,
            needs_setup: row.needs_setup,
        })
        .collect()
}

/// The interactive sign-in choices for a credential-capable harness. The manual credential
/// form remains available when neither choice applies.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct HarnessAuthenticationChoices {
    /// Offer instructions to select the managed gateway on the host.
    pub managed_gateway: bool,
    /// Offer the harness's personal login.
    pub personal: bool,
}

/// Returns no choices for an inaccessible host or unsupported harness. When detection failed,
/// the manual host-side setup instructions remain available, as on older hosts.
#[must_use]
#[uniffi::export]
pub fn harness_authentication_choices(
    catalog: HarnessSetupCatalog,
    harness: String,
    host_id: String,
    detected: Option<Vec<DetectedCredential>>,
) -> Option<HarnessAuthenticationChoices> {
    let catalog = core::HarnessSetupCatalog::from(catalog);
    let host = catalog.host(&host_id)?;
    core::authable(&catalog.features, &harness, Some(host)).then(|| HarnessAuthenticationChoices {
        managed_gateway: !host.accounts_supported
            || detected.is_none_or(|items| items.iter().any(|item| item.family == "databricks")),
        personal: matches!(
            omnigent_core::harness_accounts::account_key(&harness).as_str(),
            "claude" | "codex"
        ),
    })
}

session_methods! {
    /// The setup features, the harnesses' setup steps and the hosts.
    async fn harness_setup_catalog() -> HarnessSetupCatalog => into |s| s.harness_setup_catalog();
    /// The credentials `host_id` already has, for adopting one.
    async fn detected_credentials(host_id: String) -> Vec<DetectedCredential>
        => |s| s.detected_credentials(&host_id);
}

#[uniffi::export]
impl ClientCore {
    /// Installs `harness` on `host_id`; returns the host's refreshed readiness. Never retried.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` before any request, and the write errors.
    pub async fn install_harness(
        &self,
        host_id: String,
        harness: String,
    ) -> Result<Vec<HarnessAvailabilityEntry>, CoreError> {
        self.sessions()
            .install_harness(&host_id, &harness)
            .await
            .map(entries)
            .map_err(CoreError::from)
    }

    /// Writes a credential for `harness` on `host_id`; returns the host's refreshed readiness.
    /// Never retried.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` and `InvalidInput` before any request, and
    /// the write errors.
    pub async fn store_harness_credential(
        &self,
        host_id: String,
        harness: String,
        input: HarnessCredentialInput,
    ) -> Result<Vec<HarnessAvailabilityEntry>, CoreError> {
        self.sessions()
            .store_harness_credential(&host_id, &harness, &input)
            .await
            .map(entries)
            .map_err(CoreError::from)
    }
}
