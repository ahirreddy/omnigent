//! Harness setup, accounts, and device sign-in.

use omnigent_core::harness_accounts as accounts_core;
pub use omnigent_core::harness_accounts::{
    AccountProvider as HarnessAccountProvider, LoginStart as HarnessLoginStart,
    LoginStartOutcome as HarnessLoginStartOutcome, LoginState as HarnessLoginState,
};
use omnigent_core::harness_setup as setup;
pub use omnigent_core::harness_setup::{
    CredentialInput as HarnessCredentialInput, DetectedCredential, HarnessAvailability,
    HarnessDefinition, ResolvedSetupStep, SetupStep, SetupStepControl, SetupStepStatus,
};

use crate::client::ClientCore;
use crate::macros::{
    bidi_struct_from, entry_pairs, export_fns, ffi_records, session_methods, struct_from,
};

ffi_records! {
    pub struct HarnessAccount {
        kind: String, email: Option<String>, org: Option<String>, plan: Option<String>,
        providers: Vec<HarnessAccountProvider>, expired: bool, identity: Option<String>,
    }
    pub struct HarnessAccountEntry { key: String, account: HarnessAccount }
    pub struct GatewayInferenceEntry { harness: String, enabled: bool }
    pub struct HarnessDetail {
        harness: String, name: String, host_name: String, account: Option<HarnessAccount>,
        supports_device_login: bool, personal_login_command: Option<String>,
    }
    pub struct HarnessHostSnapshot {
        harnesses: Option<Vec<HarnessAvailabilityEntry>>,
        accounts: Option<Vec<HarnessAccountEntry>>,
        gateway_inference: Option<Vec<GatewayInferenceEntry>>,
    }
    pub struct HarnessLoginStatus {
        state: HarnessLoginState, error: Option<String>, snapshot: HarnessHostSnapshot,
    }
    pub struct HarnessAvailabilityEntry { harness: String, availability: HarnessAvailability }
    pub struct SetupHost {
        host_id: String, name: String, status: String, sandbox_provider: Option<String>,
        harnesses: Option<Vec<HarnessAvailabilityEntry>>, ?accounts: Option<Vec<HarnessAccountEntry>>,
        ?gateway_inference: Option<Vec<GatewayInferenceEntry>>, ?login_supported: bool,
        ?accounts_supported: bool,
    }
    pub struct HarnessSetupCatalog {
        harness_install: bool, installable_harnesses: Vec<String>,
        harnesses: Vec<HarnessDefinition>, hosts: Vec<SetupHost>,
    }
    pub struct HarnessSetupPlan {
        harness: String, label: String, host_name: Option<String>,
        steps: Vec<ResolvedSetupStep>, all_done: bool, needs_omni_setup: bool,
    }
    pub struct HarnessAuthenticationChoices { managed_gateway: bool, personal: bool }
}

entry_pairs! {
    (availability_entries, availability_map): HarnessAvailability => HarnessAvailabilityEntry { harness, availability };
    (account_entries, account_map): accounts_core::HarnessAccount => HarnessAccountEntry { key, account, into };
    (gateway_entries, gateway_map): bool => GatewayInferenceEntry { harness, enabled };
}

bidi_struct_from! {
    accounts_core::HarnessAccount, HarnessAccount {
        same: [kind, email, org, plan, providers, expired],
        pre_b(a): { identity: a.identity() },
    };
    accounts_core::HostSnapshot, HarnessHostSnapshot {
        to_b(s): {
            harnesses: s.harnesses.map(availability_entries),
            accounts: s.accounts.map(account_entries),
            gateway_inference: s.gateway_inference.map(gateway_entries),
        },
        to_a(s): {
            harnesses: s.harnesses.map(availability_map),
            accounts: s.accounts.map(account_map),
            gateway_inference: s.gateway_inference.map(gateway_map),
        },
    };
    setup::HarnessSetupCatalog, HarnessSetupCatalog {
        same: [harnesses], vec_into: [hosts],
        to_b(c): { harness_install: c.features.harness_install, installable_harnesses: c.features.installable_harnesses },
        to_a(c): { features: setup::SetupFeatures { harness_install: c.harness_install, installable_harnesses: c.installable_harnesses } },
    };
    setup::SetupHost, SetupHost {
        same: [host_id, name, status, sandbox_provider, login_supported, accounts_supported],
        to_b(h): {
            harnesses: h.harnesses.map(availability_entries),
            accounts: h.accounts.map(account_entries),
            gateway_inference: h.gateway_inference.map(gateway_entries),
        },
        to_a(h): {
            harnesses: h.harnesses.map(availability_map),
            accounts: h.accounts.map(account_map),
            gateway_inference: h.gateway_inference.map(gateway_map),
        },
    };
}

struct_from! {
    accounts_core::LoginStatus => HarnessLoginStatus { same: [state, error], into: [snapshot] };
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
        let host: setup::SetupHost = catalog.hosts.iter().find(|h| h.host_id == host_id).cloned()?.into();
        Some(HarnessDetail {
            harness: harness.clone(),
            name,
            host_name: host.name.clone(),
            account: host.account(&harness).cloned().map(Into::into),
            supports_device_login: accounts_core::supports_device_login(&host, &harness),
            personal_login_command: accounts_core::personal_login_command(
                &harness, configured_login(&catalog, &harness).as_deref(),
            ),
        })
    };
    fn harness_snapshot_is_ready(snapshot: HarnessHostSnapshot, harness: String) -> bool
        => accounts_core::HostSnapshot::from(snapshot).is_ready(&harness);
    fn harness_setup_catalog_applying_snapshot(catalog: HarnessSetupCatalog, host_id: String, snapshot: HarnessHostSnapshot) -> HarnessSetupCatalog => {
        let (mut catalog, snapshot) = (catalog, accounts_core::HostSnapshot::from(snapshot));
        if let Some(host) = catalog.hosts.iter_mut().find(|h| h.host_id == host_id) {
            let mut updated = setup::SetupHost::from(host.clone());
            snapshot.apply(&mut updated);
            *host = SetupHost::from(updated);
        }
        catalog
    };
    fn harness_setup_plan(catalog: HarnessSetupCatalog, harness: String, host_id: String) -> HarnessSetupPlan => {
        let c = setup::HarnessSetupCatalog::from(catalog);
        let (host, def) = (c.host(&host_id), c.definition(&harness));
        let plan = setup::setup_plan(def, &harness, host, &c.features);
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
        let c = setup::HarnessSetupCatalog::from(catalog);
        let host = c.host(&host_id)?;
        setup::authable(&c.features, &harness, Some(host)).then(|| HarnessAuthenticationChoices {
            managed_gateway: !host.accounts_supported || detected.is_none_or(|items| items.iter().any(|i| i.family == "databricks")),
            personal: matches!(accounts_core::account_key(&harness).as_str(), "claude" | "codex"),
        })
    };
}

session_methods! {
    fwd start_harness_login(host_id: String = r, harness: String = r) -> HarnessLoginStartOutcome;
    fwd harness_login_status(host_id: String = r, harness: String = r, login_id: String = r) -> HarnessLoginStatus => into;
    fwd cancel_harness_login(host_id: String = r, harness: String = r, login_id: String = r) -> ();
    fwd refresh_harnesses(host_id: String = r) -> HarnessHostSnapshot => into;
    fwd harness_setup_catalog() -> HarnessSetupCatalog => into;
    fwd detected_credentials(host_id: String = r) -> Vec<DetectedCredential>;
    async fn install_harness(host_id: String, harness: String) -> Vec<HarnessAvailabilityEntry>
        => |s| async move { s.install_harness(&host_id, &harness).await.map(availability_entries) };
    async fn store_harness_credential(host_id: String, harness: String, input: HarnessCredentialInput) -> Vec<HarnessAvailabilityEntry>
        => |s| async move { s.store_harness_credential(&host_id, &harness, &input).await.map(availability_entries) };
}
