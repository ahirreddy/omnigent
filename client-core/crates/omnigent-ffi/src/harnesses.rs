//! Harness setup, accounts, device sign-in, startup commands, and host MCP/skill/plugin inventory.

use omnigent_core::harness_accounts as accounts_core;
pub use omnigent_core::harness_accounts::{
    AccountProvider as HarnessAccountProvider, CredentialAction as HarnessCredentialAction,
    FixMode as HarnessFixMode, HarnessWarning as HarnessDetailWarning,
    LoginStart as HarnessLoginStart, LoginStartOutcome as HarnessLoginStartOutcome,
    LoginState as HarnessLoginState,
};
use omnigent_core::harness_inventory::{self as inv_core, McpRow, McpSwitch, PluginRow};
pub use omnigent_core::harness_inventory::{
    InventoryRead as InventoryReadState, SkillContent as SkillContentRecord,
    SkillRow as InventorySkill,
};
use omnigent_core::harness_setup as setup;
pub use omnigent_core::harness_setup::{
    CredentialInput as HarnessCredentialInput, DetectedCredential, HarnessAvailability,
    HarnessDefinition, ResolvedSetupStep, SetupStep, SetupStepControl, SetupStepStatus,
};
use omnigent_core::mcp_tools as mcp;
pub use omnigent_core::mcp_tools::{McpConnection, McpTool};

use crate::client::ClientCore;
use crate::macros::{
    bidi_struct_from, entry_pairs, enum_from, export_fns, ffi_enums, ffi_records, map_vec,
    session_methods, struct_from,
};

ffi_records! {
    pub struct HarnessAccount {
        kind: String, email: Option<String>, org: Option<String>, plan: Option<String>,
        providers: Vec<HarnessAccountProvider>, expired: bool, identity: Option<String>,
    }
    pub struct HarnessAccountEntry { key: String, account: HarnessAccount }
    pub struct GatewayInferenceEntry { harness: String, enabled: bool }
    pub struct HarnessDetail {
        harness: String, name: String, host_name: String, ready: bool, status: Option<String>,
        can_fix: bool, mode: HarnessFixMode, warning: Option<HarnessDetailWarning>,
        credential_label: String, credential_description: String, credential_warning: bool,
        credential_action: Option<HarnessCredentialAction>, account: Option<HarnessAccount>,
        supports_device_login: bool, personal_login_command: Option<String>,
    }
    pub struct HarnessHostSnapshot {
        harnesses: Option<Vec<HarnessAvailabilityEntry>>,
        accounts: Option<Vec<HarnessAccountEntry>>,
        gateway_inference: Option<Vec<GatewayInferenceEntry>>,
    }
    pub struct HarnessInstallOutcome { snapshot: HarnessHostSnapshot, version: Option<String> }
    pub struct HarnessLoginStatus {
        state: HarnessLoginState, error: Option<String>, snapshot: HarnessHostSnapshot,
    }
    pub struct HarnessStartup {
        command: String, found: bool, source: String, args: Option<Vec<String>>, arg_count: u64,
        environment: Option<Vec<HarnessStartupVariable>>, inherits_environment: bool,
        unset: Vec<String>, host_outdated: bool,
    }
    pub struct HarnessStartupVariable { name: String, value: String }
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
    pub struct HarnessInventoryRow {
        harness: String, name: String, description: String, ready: bool,
        status: Option<String>, needs_setup: bool,
    }
    pub struct HarnessAuthenticationChoices { managed_gateway: bool, personal: bool }
    pub struct InventoryMcpServer {
        id: String, title: String, detail: Option<String>, is_off: bool, ?name: String,
        ?plugin: Option<String>, ?source_id: Option<String>, ?switch_harness: Option<String>,
        ?switch_locked: bool,
    }
    pub struct InventoryPlugin {
        id: String, name: String, detail: String, description: Option<String>,
        skills: Vec<InventorySkill>, mcp_servers: Vec<InventoryMcpServer>,
        skills_notice: Option<String>, mcp_notice: Option<String>,
    }
    pub struct HarnessInventoryRecord {
        mcp_servers: Vec<InventoryMcpServer>, skills: Vec<InventorySkill>,
        plugins: Vec<InventoryPlugin>, mcp_read: InventoryReadState,
        skills_read: InventoryReadState, plugins_read: InventoryReadState,
    }
}

ffi_enums! {
    [Clone, PartialEq, Eq, Hash]
    pub enum HarnessStartupRead { Loaded { startup: HarnessStartup }, NotReported, HostOutdated }
    [Clone, PartialEq, Eq, Hash]
    pub enum McpToolsRead {
        Probed { tools: Vec<McpTool>, connection: McpConnection, truncated: bool },
        RouteMissing, HostOutdated, Busy,
    }
}

entry_pairs! {
    (availability_entries, availability_map): HarnessAvailability => HarnessAvailabilityEntry { harness, availability };
    (account_entries, account_map): accounts_core::HarnessAccount => HarnessAccountEntry { key, account, into };
    (gateway_entries, gateway_map): bool => GatewayInferenceEntry { harness, enabled };
}

bidi_struct_from!(accounts_core::HarnessAccount, HarnessAccount {
    same: [kind, email, org, plan, providers, expired],
    pre_b(a): { identity: a.identity() },
});
bidi_struct_from!(accounts_core::HostSnapshot, HarnessHostSnapshot {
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
});
bidi_struct_from!(setup::HarnessSetupCatalog, HarnessSetupCatalog {
    same: [harnesses],
    vec_into: [hosts],
    to_b(c): {
        harness_install: c.features.harness_install,
        installable_harnesses: c.features.installable_harnesses,
    },
    to_a(c): {
        features: setup::SetupFeatures {
            harness_install: c.harness_install,
            installable_harnesses: c.installable_harnesses,
        },
    },
});
bidi_struct_from!(setup::SetupHost, SetupHost {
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
});
bidi_struct_from!(McpRow, InventoryMcpServer {
    same: [id, title, detail, is_off, name, plugin, source_id],
    to_b(r): {
        switch_harness: r.switch.as_ref().map(|s| s.harness.clone()),
        switch_locked: r.switch.as_ref().is_some_and(|s| s.locked),
    },
    to_a(s): {
        switch: s.switch_harness.map(|harness| McpSwitch {
            harness, enabled: !s.is_off, locked: s.switch_locked,
        }),
    },
});
struct_from!(accounts_core::HarnessStartup => HarnessStartup {
    same: [command, found, source, args, arg_count, inherits_environment, unset, host_outdated],
    set(s): {
        environment: s.environment.map(|vars| {
            vars.into_iter().map(|(name, value)| HarnessStartupVariable { name, value }).collect()
        }),
    },
});
struct_from!(accounts_core::InstallOutcome => HarnessInstallOutcome {
    same: [version], into: [snapshot],
});
struct_from!(accounts_core::LoginStatus => HarnessLoginStatus {
    same: [state, error], into: [snapshot],
});
struct_from!(PluginRow => InventoryPlugin {
    same: [id, name, detail, description, skills, skills_notice, mcp_notice],
    vec_into: [mcp_servers],
});
enum_from!(accounts_core::StartupRead => HarnessStartupRead {
    unit: [NotReported, HostOutdated],
    S::Loaded(startup) => Self::Loaded { startup: startup.into() },
});
enum_from!(mcp::McpToolsRead => McpToolsRead {
    unit: [RouteMissing, HostOutdated, Busy],
    S::Probed(f) => Self::Probed { tools: f.tools, connection: f.connection, truncated: f.truncated },
});
struct_from!(inv_core::HostInventory => HarnessInventoryRecord {
    set(r): {
        mcp_servers: map_vec(r.inventory.mcp_servers), skills: r.inventory.skills,
        plugins: map_vec(r.inventory.plugins), mcp_read: r.mcp_servers,
        skills_read: r.skills, plugins_read: r.plugins,
    },
});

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
        let features = setup::SetupFeatures {
            harness_install: catalog.harness_install,
            installable_harnesses: catalog.installable_harnesses.clone(),
        };
        let d = accounts_core::harness_detail(&host, &harness, &name, &features);
        Some(HarnessDetail {
            harness: harness.clone(), name, host_name: host.name.clone(), ready: d.ready,
            status: d.status, can_fix: d.can_fix, mode: d.mode, warning: d.warning,
            credential_label: d.credential.label, credential_description: d.credential.description,
            credential_warning: d.credential.warning, credential_action: d.credential.action,
            account: host.account(&harness).cloned().map(Into::into),
            supports_device_login: accounts_core::supports_device_login(&host, &harness),
            personal_login_command: accounts_core::personal_login_command(
                &harness, configured_login(&catalog, &harness).as_deref(), None,
            ),
        })
    };
    fn harness_personal_login_command(catalog: HarnessSetupCatalog, harness: String, email: Option<String>) -> Option<String>
        => accounts_core::personal_login_command(&harness, configured_login(&catalog, &harness).as_deref(), email.as_deref());
    fn harness_snapshot_is_ready(snapshot: HarnessHostSnapshot, harness: String) -> bool
        => accounts_core::HostSnapshot::from(snapshot).is_ready(&harness);
    fn harness_setup_catalog_applying_snapshot(catalog: HarnessSetupCatalog, host_id: String, snapshot: HarnessHostSnapshot) -> HarnessSetupCatalog => {
        let mut catalog = catalog;
        let snapshot = accounts_core::HostSnapshot::from(snapshot);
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
    fn harness_inventory(catalog: HarnessSetupCatalog, host_id: String) -> Vec<HarnessInventoryRow> => {
        let host = catalog.hosts.into_iter().find(|h| h.host_id == host_id).map(setup::SetupHost::from);
        setup::inventory(host.as_ref()).into_iter().map(|r| HarnessInventoryRow {
            harness: r.harness.harness.to_owned(), name: r.harness.name.to_owned(),
            description: r.harness.description.to_owned(), ready: r.ready, status: r.status, needs_setup: r.needs_setup,
        }).collect()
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
    fn harness_inventory_family(harness: String) -> Option<String> => inv_core::inventory_family(&harness).map(str::to_owned);
}

session_methods! {
    fwd install_harness_reporting(host_id: String = r, harness: String = r) -> HarnessInstallOutcome => into;
    fwd start_harness_login(host_id: String = r, harness: String = r) -> HarnessLoginStartOutcome;
    fwd harness_login_status(host_id: String = r, harness: String = r, login_id: String = r) -> HarnessLoginStatus => into;
    fwd cancel_harness_login(host_id: String = r, harness: String = r, login_id: String = r) -> ();
    fwd sign_out_harness(host_id: String = r, harness: String = r) -> HarnessHostSnapshot => into;
    fwd refresh_harnesses(host_id: String = r) -> HarnessHostSnapshot => into;
    fwd refresh_harness_accounts(host_id: String = r) -> Option<HarnessHostSnapshot> => opt;
    fwd harness_startup(host_id: String = r, harness: String = r, host_name: String = r) -> HarnessStartupRead => into;
    fwd harness_setup_catalog() -> HarnessSetupCatalog => into;
    fwd detected_credentials(host_id: String = r) -> Vec<DetectedCredential>;
    fwd harness_catalog = host_harness_inventory(host_id: String = r, harness: String = r) -> HarnessInventoryRecord => into;
    fwd mcp_server_tools(host_id: String = r, harness: String = r, server: String = r, plugin: Option<String> = d, source_id: Option<String> = d) -> McpToolsRead => into;
    fwd harness_skill_content = host_skill_content(host_id: String = r, harness: String = r, name: String = r, source_id: Option<String> = d) -> SkillContentRecord;
    async fn install_harness(host_id: String, harness: String) -> Vec<HarnessAvailabilityEntry>
        => |s| async move { s.install_harness(&host_id, &harness).await.map(availability_entries) };
    async fn store_harness_credential(host_id: String, harness: String, input: HarnessCredentialInput) -> Vec<HarnessAvailabilityEntry>
        => |s| async move { s.store_harness_credential(&host_id, &harness, &input).await.map(availability_entries) };
    async fn set_mcp_server_enabled(host_id: String, server: InventoryMcpServer, enabled: bool) -> bool
        => |s| async move { s.set_host_mcp_server_enabled(&host_id, &server.into(), enabled).await.map(|s| s.enabled != Some(false)) };
}
