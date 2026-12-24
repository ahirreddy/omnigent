//! Harness setup, accounts, device sign-in, startup commands, and host MCP/skill/plugin inventory.

use std::collections::BTreeMap;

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
use crate::errors::CoreError;
use crate::macros::{
    bidi_struct_from, export_fns, ffi_records, map_vec, session_methods, struct_from,
};

ffi_records! {
    /// Non-secret account a harness is signed in with on a host.
    pub struct HarnessAccount {
        kind: String, email: Option<String>, org: Option<String>, plan: Option<String>,
        providers: Vec<HarnessAccountProvider>, expired: bool, identity: Option<String>,
    }
    /// One harness account keyed by account name.
    pub struct HarnessAccountEntry { key: String, account: HarnessAccount }
    /// Whether one harness uses gateway inference.
    pub struct GatewayInferenceEntry { harness: String, enabled: bool }
    /// One harness's readiness and fix details on a host.
    pub struct HarnessDetail {
        harness: String, name: String, host_name: String, ready: bool, status: Option<String>,
        can_fix: bool, mode: HarnessFixMode, warning: Option<HarnessDetailWarning>,
        credential_label: String, credential_description: String, credential_warning: bool,
        credential_action: Option<HarnessCredentialAction>, account: Option<HarnessAccount>,
        supports_device_login: bool, personal_login_command: Option<String>,
    }
    /// Readiness, accounts, and gateway inference reported by a host fix or refresh.
    pub struct HarnessHostSnapshot {
        harnesses: Option<Vec<HarnessAvailabilityEntry>>,
        accounts: Option<Vec<HarnessAccountEntry>>,
        gateway_inference: Option<Vec<GatewayInferenceEntry>>,
    }
    /// Outcome of installing or updating a harness.
    pub struct HarnessInstallOutcome { snapshot: HarnessHostSnapshot, version: Option<String> }
    /// Status of a device-code harness sign-in.
    pub struct HarnessLoginStatus {
        state: HarnessLoginState, error: Option<String>, snapshot: HarnessHostSnapshot,
    }
    /// Harness startup command and environment details on a host.
    pub struct HarnessStartup {
        command: String, found: bool, source: String, args: Option<Vec<String>>, arg_count: u64,
        environment: Option<Vec<HarnessStartupVariable>>, inherits_environment: bool,
        unset: Vec<String>, host_outdated: bool,
    }
    /// One environment override for a harness startup command.
    pub struct HarnessStartupVariable { name: String, value: String }
    /// One harness's availability on a host.
    pub struct HarnessAvailabilityEntry { harness: String, availability: HarnessAvailability }
    /// A host record for harness setup.
    pub struct SetupHost {
        host_id: String, name: String, status: String, sandbox_provider: Option<String>,
        harnesses: Option<Vec<HarnessAvailabilityEntry>>,
        #[uniffi(default)] accounts: Option<Vec<HarnessAccountEntry>>,
        #[uniffi(default)] gateway_inference: Option<Vec<GatewayInferenceEntry>>,
        #[uniffi(default)] login_supported: bool,
        #[uniffi(default)] accounts_supported: bool,
    }
    /// Setup features, harness definitions, and hosts.
    pub struct HarnessSetupCatalog {
        harness_install: bool, installable_harnesses: Vec<String>,
        harnesses: Vec<HarnessDefinition>, hosts: Vec<SetupHost>,
    }
    /// Resolved setup checklist for a harness on a host.
    pub struct HarnessSetupPlan {
        harness: String, label: String, host_name: Option<String>,
        steps: Vec<ResolvedSetupStep>, all_done: bool, needs_omni_setup: bool,
    }
    /// One harness row in Settings.
    pub struct HarnessInventoryRow {
        harness: String, name: String, description: String, ready: bool,
        status: Option<String>, needs_setup: bool,
    }
    /// Interactive sign-in options for a credential-capable harness.
    pub struct HarnessAuthenticationChoices { managed_gateway: bool, personal: bool }
    /// One MCP server row in a host's harness inventory.
    pub struct InventoryMcpServer {
        id: String, title: String, detail: Option<String>, is_off: bool,
        #[uniffi(default)] name: String,
        #[uniffi(default)] plugin: Option<String>,
        #[uniffi(default)] source_id: Option<String>,
        #[uniffi(default)] switch_harness: Option<String>,
        #[uniffi(default)] switch_locked: bool,
    }
    /// One plugin row with its skills and MCP servers.
    pub struct InventoryPlugin {
        id: String, name: String, detail: String, description: Option<String>,
        skills: Vec<InventorySkill>, mcp_servers: Vec<InventoryMcpServer>,
        skills_notice: Option<String>, mcp_notice: Option<String>,
    }
    /// Harness MCP servers, skills, plugins, and read statuses on a host.
    pub struct HarnessInventoryRecord {
        mcp_servers: Vec<InventoryMcpServer>, skills: Vec<InventorySkill>,
        plugins: Vec<InventoryPlugin>, mcp_read: InventoryReadState,
        skills_read: InventoryReadState, plugins_read: InventoryReadState,
    }
}

/// A harness's startup command, or why the host did not report it.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror core StartupRead outcomes")]
pub enum HarnessStartupRead {
    Loaded { startup: HarnessStartup },
    NotReported,
    HostOutdated,
}

/// Result of probing an MCP server's tools on a host.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror core McpToolsRead outcomes")]
pub enum McpToolsRead {
    Probed {
        tools: Vec<McpTool>,
        connection: McpConnection,
        truncated: bool,
    },
    RouteMissing,
    HostOutdated,
    Busy,
}

fn availability_entries(
    map: BTreeMap<String, HarnessAvailability>,
) -> Vec<HarnessAvailabilityEntry> {
    map.into_iter()
        .map(|(harness, availability)| HarnessAvailabilityEntry {
            harness,
            availability,
        })
        .collect()
}

fn availability_map(items: Vec<HarnessAvailabilityEntry>) -> BTreeMap<String, HarnessAvailability> {
    items
        .into_iter()
        .map(|e| (e.harness, e.availability))
        .collect()
}

fn account_entries(
    map: BTreeMap<String, accounts_core::HarnessAccount>,
) -> Vec<HarnessAccountEntry> {
    map.into_iter()
        .map(|(key, account)| HarnessAccountEntry {
            key,
            account: account.into(),
        })
        .collect()
}

fn account_map(items: Vec<HarnessAccountEntry>) -> BTreeMap<String, accounts_core::HarnessAccount> {
    items
        .into_iter()
        .map(|e| (e.key, e.account.into()))
        .collect()
}

fn gateway_entries(map: BTreeMap<String, bool>) -> Vec<GatewayInferenceEntry> {
    map.into_iter()
        .map(|(harness, enabled)| GatewayInferenceEntry { harness, enabled })
        .collect()
}

fn gateway_map(items: Vec<GatewayInferenceEntry>) -> BTreeMap<String, bool> {
    items.into_iter().map(|e| (e.harness, e.enabled)).collect()
}

bidi_struct_from! {
    accounts_core::HarnessAccount, HarnessAccount {
        same: [kind, email, org, plan, providers, expired],
        pre_b(account): { identity: account.identity() },
    }
}

bidi_struct_from! {
    accounts_core::HostSnapshot, HarnessHostSnapshot {
        to_b(snapshot): {
            harnesses: snapshot.harnesses.map(availability_entries),
            accounts: snapshot.accounts.map(account_entries),
            gateway_inference: snapshot.gateway_inference.map(gateway_entries),
        },
        to_a(snapshot): {
            harnesses: snapshot.harnesses.map(availability_map),
            accounts: snapshot.accounts.map(account_map),
            gateway_inference: snapshot.gateway_inference.map(gateway_map),
        },
    }
}

bidi_struct_from! {
    setup::HarnessSetupCatalog, HarnessSetupCatalog {
        same: [harnesses],
        vec_into: [hosts],
        to_b(catalog): {
            harness_install: catalog.features.harness_install,
            installable_harnesses: catalog.features.installable_harnesses,
        },
        to_a(catalog): {
            features: setup::SetupFeatures {
                harness_install: catalog.harness_install,
                installable_harnesses: catalog.installable_harnesses,
            },
        },
    }
}

bidi_struct_from! {
    setup::SetupHost, SetupHost {
        same: [host_id, name, status, sandbox_provider, login_supported, accounts_supported],
        to_b(host): {
            harnesses: host.harnesses.map(availability_entries),
            accounts: host.accounts.map(account_entries),
            gateway_inference: host.gateway_inference.map(gateway_entries),
        },
        to_a(host): {
            harnesses: host.harnesses.map(availability_map),
            accounts: host.accounts.map(account_map),
            gateway_inference: host.gateway_inference.map(gateway_map),
        },
    }
}

bidi_struct_from! {
    McpRow, InventoryMcpServer {
        same: [id, title, detail, is_off, name, plugin, source_id],
        to_b(row): {
            switch_harness: row.switch.as_ref().map(|switch| switch.harness.clone()),
            switch_locked: row.switch.as_ref().is_some_and(|switch| switch.locked),
        },
        to_a(server): {
            switch: server.switch_harness.map(|harness| McpSwitch {
                harness,
                enabled: !server.is_off,
                locked: server.switch_locked,
            }),
        },
    }
}

struct_from!(accounts_core::HarnessStartup => HarnessStartup {
    same: [command, found, source, args, arg_count, inherits_environment, unset, host_outdated],
    set(startup): {
        environment: startup.environment.map(|vars| {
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

impl From<accounts_core::StartupRead> for HarnessStartupRead {
    fn from(read: accounts_core::StartupRead) -> Self {
        match read {
            accounts_core::StartupRead::Loaded(startup) => Self::Loaded {
                startup: startup.into(),
            },
            accounts_core::StartupRead::NotReported => Self::NotReported,
            accounts_core::StartupRead::HostOutdated => Self::HostOutdated,
        }
    }
}

impl From<mcp::McpToolsRead> for McpToolsRead {
    fn from(read: mcp::McpToolsRead) -> Self {
        match read {
            mcp::McpToolsRead::Probed(found) => Self::Probed {
                tools: found.tools,
                connection: found.connection,
                truncated: found.truncated,
            },
            mcp::McpToolsRead::RouteMissing => Self::RouteMissing,
            mcp::McpToolsRead::HostOutdated => Self::HostOutdated,
            mcp::McpToolsRead::Busy => Self::Busy,
        }
    }
}

impl From<inv_core::HostInventory> for HarnessInventoryRecord {
    fn from(read: inv_core::HostInventory) -> Self {
        Self {
            mcp_servers: map_vec(read.inventory.mcp_servers),
            skills: read.inventory.skills,
            plugins: map_vec(read.inventory.plugins),
            mcp_read: read.mcp_servers,
            skills_read: read.skills,
            plugins_read: read.plugins,
        }
    }
}

fn find_host(catalog: &HarnessSetupCatalog, host_id: &str) -> Option<setup::SetupHost> {
    catalog
        .hosts
        .iter()
        .find(|h| h.host_id == host_id)
        .cloned()
        .map(Into::into)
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
    /// Returns details and fix controls for `harness` on `host_id`.
    fn harness_detail(
        catalog: HarnessSetupCatalog,
        harness: String,
        name: String,
        host_id: String,
    ) -> Option<HarnessDetail> => {
        let host = find_host(&catalog, &host_id)?;
        let features = setup::SetupFeatures {
            harness_install: catalog.harness_install,
            installable_harnesses: catalog.installable_harnesses.clone(),
        };
        let detail = accounts_core::harness_detail(&host, &harness, &name, &features);
        Some(HarnessDetail {
            harness: harness.clone(),
            name,
            host_name: host.name.clone(),
            ready: detail.ready,
            status: detail.status,
            can_fix: detail.can_fix,
            mode: detail.mode,
            warning: detail.warning,
            credential_label: detail.credential.label,
            credential_description: detail.credential.description,
            credential_warning: detail.credential.warning,
            credential_action: detail.credential.action,
            account: host.account(&harness).cloned().map(Into::into),
            supports_device_login: accounts_core::supports_device_login(&host, &harness),
            personal_login_command: accounts_core::personal_login_command(
                &harness,
                configured_login(&catalog, &harness).as_deref(),
                None,
            ),
        })
    };
    /// Returns the personal-subscription login command for `harness`, if any.
    fn harness_personal_login_command(
        catalog: HarnessSetupCatalog,
        harness: String,
        email: Option<String>,
    ) -> Option<String> => accounts_core::personal_login_command(
        &harness,
        configured_login(&catalog, &harness).as_deref(),
        email.as_deref(),
    );
    /// Returns whether `harness` is ready in `snapshot`.
    fn harness_snapshot_is_ready(snapshot: HarnessHostSnapshot, harness: String) -> bool
        => accounts_core::HostSnapshot::from(snapshot).is_ready(&harness);
    /// Applies `snapshot` to `host_id` in `catalog`.
    fn harness_setup_catalog_applying_snapshot(
        catalog: HarnessSetupCatalog,
        host_id: String,
        snapshot: HarnessHostSnapshot,
    ) -> HarnessSetupCatalog => {
        let snapshot = accounts_core::HostSnapshot::from(snapshot);
        let mut catalog = catalog;
        if let Some(host) = catalog.hosts.iter_mut().find(|host| host.host_id == host_id) {
            let mut updated = setup::SetupHost::from(host.clone());
            snapshot.apply(&mut updated);
            *host = SetupHost::from(updated);
        }
        catalog
    };
    /// Builds the setup checklist for `harness` on `host_id`.
    fn harness_setup_plan(
        catalog: HarnessSetupCatalog,
        harness: String,
        host_id: String,
    ) -> HarnessSetupPlan => {
        let catalog = setup::HarnessSetupCatalog::from(catalog);
        let host = catalog.host(&host_id);
        let definition = catalog.definition(&harness);
        let plan = setup::setup_plan(definition, &harness, host, &catalog.features);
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
    };
    /// Applies refreshed harness availability to `host_id` in `catalog`.
    fn harness_setup_catalog_applying(
        catalog: HarnessSetupCatalog,
        host_id: String,
        harnesses: Vec<HarnessAvailabilityEntry>,
    ) -> HarnessSetupCatalog => {
        let mut catalog = catalog;
        if let Some(host) = catalog.hosts.iter_mut().find(|host| host.host_id == host_id) {
            host.harnesses = Some(harnesses);
        }
        catalog
    };
    /// Returns the Settings harness inventory rows for `host_id`.
    fn harness_inventory(catalog: HarnessSetupCatalog, host_id: String) -> Vec<HarnessInventoryRow> => {
        let host = catalog
            .hosts
            .into_iter()
            .find(|host| host.host_id == host_id)
            .map(setup::SetupHost::from);
        setup::inventory(host.as_ref())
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
    };
    /// Returns interactive sign-in choices for `harness` on `host_id`.
    fn harness_authentication_choices(
        catalog: HarnessSetupCatalog,
        harness: String,
        host_id: String,
        detected: Option<Vec<DetectedCredential>>,
    ) -> Option<HarnessAuthenticationChoices> => {
        let catalog = setup::HarnessSetupCatalog::from(catalog);
        let host = catalog.host(&host_id)?;
        setup::authable(&catalog.features, &harness, Some(host)).then(|| HarnessAuthenticationChoices {
            managed_gateway: !host.accounts_supported
                || detected.is_none_or(|items| items.iter().any(|item| item.family == "databricks")),
            personal: matches!(accounts_core::account_key(&harness).as_str(), "claude" | "codex"),
        })
    };
    /// Returns the inventory family for a native harness, if any.
    fn harness_inventory_family(harness: String) -> Option<String>
        => inv_core::inventory_family(&harness).map(str::to_owned);
}

session_methods! {
    /// Installs or updates `harness` on `host_id` and returns the version and snapshot.
    fwd install_harness_reporting(host_id: String = r, harness: String = r) -> HarnessInstallOutcome => into;
    /// Starts device-code sign-in for `harness` on `host_id`.
    fwd start_harness_login(host_id: String = r, harness: String = r) -> HarnessLoginStartOutcome;
    /// Polls device-code sign-in status.
    fwd harness_login_status(
        host_id: String = r,
        harness: String = r,
        login_id: String = r,
    ) -> HarnessLoginStatus => into;
    /// Cancels an active device-code sign-in.
    fwd cancel_harness_login(host_id: String = r, harness: String = r, login_id: String = r) -> ();
    /// Signs out `harness` on `host_id`.
    fwd sign_out_harness(host_id: String = r, harness: String = r) -> HarnessHostSnapshot => into;
    /// Refreshes harness readiness on `host_id`.
    fwd refresh_harnesses(host_id: String = r) -> HarnessHostSnapshot => into;
    /// Probes harness accounts on `host_id`.
    fwd refresh_harness_accounts(host_id: String = r) -> Option<HarnessHostSnapshot> => opt;
    /// Reads `harness`'s startup command on `host_id`.
    fwd harness_startup(
        host_id: String = r,
        harness: String = r,
        host_name: String = r,
    ) -> HarnessStartupRead => into;
    /// Reads setup features, harness steps, and hosts.
    fwd harness_setup_catalog() -> HarnessSetupCatalog => into;
    /// Lists credentials already detected on `host_id`.
    fwd detected_credentials(host_id: String = r) -> Vec<DetectedCredential>;
    /// Reads MCP servers, skills, and plugins for `harness` on `host_id`.
    fwd harness_catalog = host_harness_inventory(
        host_id: String = r,
        harness: String = r,
    ) -> HarnessInventoryRecord => into;
    /// Probes tools of an MCP server on `host_id`.
    fwd mcp_server_tools(
        host_id: String = r,
        harness: String = r,
        server: String = r,
        plugin: Option<String> = d,
        source_id: Option<String> = d,
    ) -> McpToolsRead => into;
    /// Reads a skill's contents on `host_id`.
    fwd harness_skill_content = host_skill_content(
        host_id: String = r,
        harness: String = r,
        name: String = r,
        source_id: Option<String> = d,
    ) -> SkillContentRecord;
}

#[uniffi::export]
impl ClientCore {
    /// Installs `harness` on `host_id` and returns refreshed availability.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn install_harness(
        &self,
        host_id: String,
        harness: String,
    ) -> Result<Vec<HarnessAvailabilityEntry>, CoreError> {
        self.sessions()
            .install_harness(&host_id, &harness)
            .await
            .map(availability_entries)
            .map_err(CoreError::from)
    }

    /// Stores a credential for `harness` on `host_id` and returns refreshed availability.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn store_harness_credential(
        &self,
        host_id: String,
        harness: String,
        input: HarnessCredentialInput,
    ) -> Result<Vec<HarnessAvailabilityEntry>, CoreError> {
        self.sessions()
            .store_harness_credential(&host_id, &harness, &input)
            .await
            .map(availability_entries)
            .map_err(CoreError::from)
    }

    /// Enables or disables `server` for Omnigent sessions on `host_id`.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn set_mcp_server_enabled(
        &self,
        host_id: String,
        server: InventoryMcpServer,
        enabled: bool,
    ) -> Result<bool, CoreError> {
        self.sessions()
            .set_host_mcp_server_enabled(&host_id, &server.into(), enabled)
            .await
            .map(|server| server.enabled != Some(false))
            .map_err(CoreError::from)
    }
}
