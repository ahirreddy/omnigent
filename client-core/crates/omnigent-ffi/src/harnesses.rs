//! Harness setup, accounts, and device sign-in.

use omnigent_core::harness_accounts as accounts_core;
pub use omnigent_core::harness_accounts::{
    AccountProvider as HarnessAccountProvider, GatewayInferenceEntry, HarnessAccount,
    HarnessAccountEntry, HostSnapshot as HarnessHostSnapshot, LoginStart as HarnessLoginStart,
    LoginStartOutcome as HarnessLoginStartOutcome, LoginState as HarnessLoginState,
    LoginStatus as HarnessLoginStatus,
};
pub use omnigent_core::harness_setup::{
    CredentialInput as HarnessCredentialInput, DetectedCredential, HarnessAvailability,
    HarnessAvailabilityEntry, HarnessDefinition, HarnessSetupCatalog, ResolvedSetupStep, SetupHost,
    SetupStep, SetupStepControl, SetupStepStatus,
};

use crate::client::ClientCore;
use crate::macros::{export_fns, ffi_records, session_methods};

ffi_records! {
    pub struct HarnessDetail {
        harness: String, name: String, host_name: String, account: Option<HarnessAccount>,
        supports_device_login: bool, personal_login_command: Option<String>,
    }
    pub struct HarnessSetupPlan {
        harness: String, label: String, host_name: Option<String>,
        steps: Vec<ResolvedSetupStep>, all_done: bool, needs_omni_setup: bool,
    }
    pub struct HarnessAuthenticationChoices { managed_gateway: bool, personal: bool }
}

fn configured_login(catalog: &HarnessSetupCatalog, harness: &str) -> Option<String> {
    catalog
        .harnesses
        .iter()
        .find(|def| def.id == harness)?
        .setup_steps
        .iter()
        .find(|step| step.kind == "auth")?
        .command
        .clone()
}

export_fns! {
    fn harness_detail(catalog: HarnessSetupCatalog, harness: String, name: String, host_id: String) -> Option<HarnessDetail> => {
        let host = catalog.host(&host_id)?;
        Some(HarnessDetail {
            harness: harness.clone(),
            name,
            host_name: host.name.clone(),
            account: host.account(&harness).cloned(),
            supports_device_login: accounts_core::supports_device_login(host, &harness),
            personal_login_command: accounts_core::personal_login_command(
                &harness, configured_login(&catalog, &harness).as_deref(),
            ),
        })
    };
    fn harness_snapshot_is_ready(snapshot: HarnessHostSnapshot, harness: String) -> bool
        => snapshot.is_ready(&harness);
    fn harness_setup_catalog_applying_snapshot(catalog: HarnessSetupCatalog, host_id: String, snapshot: HarnessHostSnapshot) -> HarnessSetupCatalog => {
        let mut catalog = catalog;
        if let Some(host) = catalog.hosts.iter_mut().find(|h| h.host_id == host_id) {
            snapshot.apply(host);
        }
        catalog
    };
    fn harness_setup_plan(catalog: HarnessSetupCatalog, harness: String, host_id: String) -> HarnessSetupPlan => {
        let (host, def) = (catalog.host(&host_id), catalog.definition(&harness));
        let plan = catalog.setup_plan(def, &harness, host);
        HarnessSetupPlan {
            label: def.map_or_else(|| omnigent_core::config::session::harness_label(Some(&harness)), |d| d.label.clone()),
            host_name: host.map(|h| h.name.clone()),
            harness: plan.harness, all_done: plan.all_done, needs_omni_setup: plan.needs_omni_setup, steps: plan.steps,
        }
    };
    fn harness_setup_catalog_applying(catalog: HarnessSetupCatalog, host_id: String, harnesses: Vec<HarnessAvailabilityEntry>) -> HarnessSetupCatalog => {
        let mut catalog = catalog;
        if let Some(host) = catalog.hosts.iter_mut().find(|h| h.host_id == host_id) {
            host.harnesses = Some(harnesses);
        }
        catalog
    };
    fn harness_authentication_choices(
        catalog: HarnessSetupCatalog, harness: String, host_id: String, detected: Option<Vec<DetectedCredential>>,
    ) -> Option<HarnessAuthenticationChoices> => {
        let host = catalog.host(&host_id)?;
        catalog.authable(&harness, Some(host)).then(|| HarnessAuthenticationChoices {
            managed_gateway: !host.accounts_supported || detected.is_none_or(|items| items.iter().any(|i| i.family == "databricks")),
            personal: matches!(accounts_core::account_key(&harness).as_str(), "claude" | "codex"),
        })
    };
}

session_methods! {
    fwd start_harness_login(host_id: String = r, harness: String = r) -> HarnessLoginStartOutcome;
    fwd harness_login_status(host_id: String = r, harness: String = r, login_id: String = r) -> HarnessLoginStatus;
    fwd cancel_harness_login(host_id: String = r, harness: String = r, login_id: String = r) -> ();
    fwd refresh_harnesses(host_id: String = r) -> HarnessHostSnapshot;
    fwd harness_setup_catalog() -> HarnessSetupCatalog;
    fwd detected_credentials(host_id: String = r) -> Vec<DetectedCredential>;
    fwd install_harness(host_id: String = r, harness: String = r) -> Vec<HarnessAvailabilityEntry>;
    fwd store_harness_credential(host_id: String = r, harness: String = r, input: HarnessCredentialInput = r) -> Vec<HarnessAvailabilityEntry>;
}
