//! Harness setup: what a harness needs on a host, and which steps this app can do for the user.

use std::collections::BTreeMap;

use serde_json::{Map, Value, json};

use crate::client::json::{as_object, opt_array, opt_bool, opt_object, opt_str, req_str};
use crate::harness_accounts::{HarnessAccount, account_key, account_map, gateway_map};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    const MIN_TMUX_VERSION: &str = "3.3";
    const HOST_SETUP_COMMAND: &str = "omni setup";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum HarnessAvailability {
        Ready, NeedsAuth, BinaryMissing, VersionTooLow, NotConfigured, TmuxUnavailable, Other { value: String }
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SetupStepStatus { Done, Todo, Unknown }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SetupStepControl { None, Install, Credential { enabled: bool }, Command { command: String } }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "HarnessCredentialInput"))] pub enum CredentialInput {
        Key { secret: String }, Gateway { base_url: String, secret: String }, Adopt { env_var: String }
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SetupStep {
        pub kind: String, pub title: String, pub detail: String, pub action: String, pub command: Option<String>, pub status_key: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct HarnessDefinition { pub id: String, pub label: String, pub setup_steps: Vec<SetupStep> }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct SetupFeatures { pub harness_install: bool, pub installable_harnesses: Vec<String> }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct SetupHost {
        pub host_id: String, pub name: String, pub status: String, pub sandbox_provider: Option<String>,
        pub harnesses: Option<BTreeMap<String, HarnessAvailability>>, pub accounts: Option<BTreeMap<String, HarnessAccount>>,
        pub gateway_inference: Option<BTreeMap<String, bool>>, pub login_supported: bool, pub accounts_supported: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ResolvedSetupStep {
        pub kind: String, pub title: String, pub detail: String, pub status: SetupStepStatus, pub control: SetupStepControl, pub command: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct HarnessSetupPlan { pub harness: String, pub steps: Vec<ResolvedSetupStep>, pub all_done: bool, pub needs_omni_setup: bool }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct DetectedCredential { pub family: String, pub source: String, pub env_var: Option<String> }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub struct InventoryHarness { pub harness: &'static str, pub name: &'static str, pub description: &'static str }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct InventoryRow { pub harness: InventoryHarness, pub ready: bool, pub status: Option<String>, pub needs_setup: bool }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct HarnessSetupCatalog { pub features: SetupFeatures, pub harnesses: Vec<HarnessDefinition>, pub hosts: Vec<SetupHost> }
}

impl HarnessAvailability {
    methods! {
        #[must_use] pub fn from_value(value: &Value) -> Self => "Maps one `configured_harnesses` value." {
            match value {
                Value::Bool(true) => Self::Ready,
                Value::Bool(false) => Self::NotConfigured,
                Value::String(text) => lut! { text.as_str();
                    "needs-auth" => Self::NeedsAuth; "binary-missing" => Self::BinaryMissing;
                    "version-too-low" => Self::VersionTooLow; "tmux-unavailable" => Self::TmuxUnavailable;
                    other => Self::Other { value: other.to_owned() };
                },
                other => Self::Other { value: other.to_string() },
            }
        }
        const fn is_not_installed(&self) -> bool { matches!(self, Self::NotConfigured | Self::BinaryMissing | Self::VersionTooLow) }
        #[must_use] pub fn label(&self) -> String => "A short status for a harness row." {
            lut! { self;
                Self::Ready => "Configured"; Self::NeedsAuth => "Needs sign-in";
                Self::BinaryMissing | Self::NotConfigured => "Not installed"; Self::VersionTooLow => "Outdated";
                Self::TmuxUnavailable => "Needs tmux"; Self::Other { .. } => "Needs setup";
            }.to_owned()
        }
    }
}

impl HarnessDefinition {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one `/v1/harnesses` row.\n# Errors\nA description of the first field with the wrong shape." {
            let object = as_object(value, "harness")?;
            let id = req_str(object, "id")?;
            let setup_steps = opt_array(object, "setup_steps")?.map(|s| s.iter().map(decode_step).collect::<Result<Vec<_>, _>>()).transpose()?.unwrap_or_default();
            Ok(Self { label: opt_str(object, "label")?.unwrap_or_else(|| id.clone()), id, setup_steps })
        }
    }
}

impl SetupFeatures {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes the setup fields of a `/v1/info` body; missing fields mean unsupported.\n# Errors\nA description of the first field with the wrong shape." {
            let object = as_object(value, "/v1/info")?;
            let harness_install = opt_object(object, "features")?.and_then(|f| f.get("harness_install")).and_then(Value::as_bool).unwrap_or(false);
            let installable_harnesses = opt_array(object, "installable_harnesses")?.map(|ids| ids.iter().filter_map(Value::as_str).map(str::to_owned).collect()).unwrap_or_default();
            Ok(Self { harness_install, installable_harnesses })
        }
    }
}

impl SetupHost {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one `GET /v1/hosts` row.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "host")?;
            Ok(build! { Self {
                host_id: req_str(o, "host_id")?, name: opt_str(o, "name")?.unwrap_or_default(), status: opt_str(o, "status")?.unwrap_or_default(),
                sandbox_provider: opt_str(o, "sandbox_provider")?, harnesses: availability_map(o)?, accounts: account_map(o)?,
                gateway_inference: gateway_map(o)?, login_supported: opt_bool(o, "harness_login_supported")?.unwrap_or(false),
                accounts_supported: opt_bool(o, "harness_accounts_supported")?.unwrap_or(false),
            } })
        }
        #[must_use] pub fn is_online(&self) -> bool => "Online." { self.status == "online" }
        #[must_use] pub fn availability(&self, harness: &str) -> Option<&HarnessAvailability> => "What the host reports for `harness`." { self.harnesses.as_ref()?.get(harness) }
        #[must_use] pub fn account(&self, harness: &str) -> Option<&HarnessAccount> => "The account `harness` is signed in with." { self.accounts.as_ref()?.get(&account_key(harness)) }
        #[must_use] pub fn gateway(&self, harness: &str) -> Option<bool> => "Whether `harness`'s inference goes through a gateway; `None` when unknown." { self.gateway_inference.as_ref()?.get(harness).copied() }
    }
}

impl DetectedCredential {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one `credentials[]` row.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "credential")?;
            Ok(Self { family: opt_str(o, "family")?.unwrap_or_default(), source: opt_str(o, "source")?.unwrap_or_default(), env_var: opt_str(o, "env_var")? })
        }
    }
}

impl HarnessSetupCatalog {
    methods! {
        #[must_use] pub fn definition(&self, harness: &str) -> Option<&HarnessDefinition> => "The definition of `harness`." { self.harnesses.iter().find(|d| d.id == harness) }
        #[must_use] pub fn host(&self, host_id: &str) -> Option<&SetupHost> => "The host `host_id`." { self.hosts.iter().find(|h| h.host_id == host_id) }
    }
}

/// The detected credential `harness` can adopt, never one of another family.
#[must_use]
#[cfg_attr(
    feature = "uniffi",
    uniffi::export(name = "adoptable_harness_credential")
)]
pub fn adoptable_credential(
    harness: &str,
    detected: &[DetectedCredential],
) -> Option<DetectedCredential> {
    let families = credential_adopt_families(harness);
    detected
        .iter()
        .find(|c| {
            c.family != "databricks"
                && c.env_var.as_deref().is_some_and(|n| !n.is_empty())
                && families.contains(&c.family.as_str())
        })
        .cloned()
}

macro_rules! inventory_table {
    ($(($harness:literal, $name:literal, $description:literal)),+ $(,)?) => {
        [$(InventoryHarness { harness: $harness, name: $name, description: $description }),+]
    };
}

/// The harnesses Settings lists (the web's `NATIVE_CODING_AGENTS`, by its sort rank).
pub const INVENTORY: [InventoryHarness; 12] = inventory_table! {
    ("claude-native", "Claude Code", "Anthropic's coding agent for understanding codebases, editing files, and running development workflows."),
    ("codex-native", "Codex", "OpenAI's coding agent for building features, fixing bugs, and working across repositories."),
    ("opencode-native", "OpenCode", "An open-source coding agent for the terminal, IDE, and desktop."),
    ("devin-native", "Devin", "Cognition's autonomous coding agent for end-to-end software tasks."),
    ("cursor-native", "Cursor", "An AI code editor with agent workflows for navigating, editing, and shipping code."),
    ("pi-native", "Pi", "A minimal, extensible coding agent harness built for terminal workflows."),
    ("antigravity-native", "Antigravity", "Google's agent-first development platform for planning and executing software tasks."),
    ("kiro-native", "Kiro", "An agentic IDE for spec-driven development, hooks, and production-ready software."),
    ("goose-native", "Goose", "An open-source local AI agent for coding, automation, and extensible workflows."),
    ("qwen-native", "Qwen Code", "An open-source terminal coding agent powered by Qwen models."),
    ("kimi-native", "Kimi", "A terminal coding agent for editing code, running commands, and completing development tasks."),
    ("hermes-native", "Hermes", "A self-improving AI agent that learns reusable skills from experience."),
};

methods! {
    pub fn availability_map(object: &Map<String, Value>) -> Result<Option<BTreeMap<String, HarnessAvailability>>, String> => "Decodes a `configured_harnesses` object; `None` when absent or null.\n# Errors\nA description when it is not an object." {
        Ok(opt_object(object, "configured_harnesses")?.map(|h| h.iter().map(|(n, v)| (n.clone(), HarnessAvailability::from_value(v))).collect()))
    }
    pub fn harness_definitions(value: &Value) -> Result<Vec<HarnessDefinition>, String> => "The definitions in a `GET /v1/harnesses` body.\n# Errors\nA description of the first field with the wrong shape." {
        let object = as_object(value, "/v1/harnesses")?;
        let mut definitions = opt_array(object, "data")?.ok_or("`data` is missing")?.iter().map(HarnessDefinition::from_value).collect::<Result<Vec<_>, _>>()?;
        for (id, steps) in opt_object(object, "setup_steps")?.into_iter().flatten() {
            let steps = steps.as_array().ok_or_else(|| format!("`setup_steps.{id}` is not a list"))?.iter().map(decode_step).collect::<Result<Vec<_>, _>>()?;
            match definitions.iter_mut().find(|d| d.id == *id) {
                Some(d) => d.setup_steps = steps,
                None => definitions.push(HarnessDefinition { id: id.clone(), label: crate::config::session::harness_label(Some(id)), setup_steps: steps }),
            }
        }
        Ok(definitions)
    }
    fn decode_step(value: &Value) -> Result<SetupStep, String> {
        let o = as_object(value, "setup step")?;
        Ok(build! { SetupStep {
            kind: req_str(o, "kind")?, title: opt_str(o, "title")?.unwrap_or_default(), detail: opt_str(o, "detail")?.unwrap_or_default(),
            action: opt_str(o, "action")?.unwrap_or_default(), command: opt_str(o, "command")?, status_key: opt_str(o, "status_key")?,
        } })
    }
    #[must_use] pub fn credential_family(harness: &str) -> Option<&'static str> => "Provider family whose credential this app can write for `harness`." {
        lut! { harness;
            "claude" | "claude-native" | "native-claude" | "pi" | "pi-native" | "native-pi" => Some("anthropic");
            "codex" | "codex-native" | "native-codex" => Some("openai");
            _ => None;
        }
    }
    #[must_use] pub fn credential_adopt_families(harness: &str) -> Vec<&'static str> => "The families whose detected credentials `harness` can adopt (Pi takes both)." {
        lut! { (credential_family(harness), harness);
            (None, _) => Vec::new();
            (Some(_), "pi" | "pi-native" | "native-pi") => vec!["anthropic", "openai"];
            (Some(family), _) => vec![family];
        }
    }
    #[must_use] pub fn installable(features: &SetupFeatures, harness: &str, host: Option<&SetupHost>) -> bool => "The server installs `harness` on `host` from the app." {
        features.harness_install && features.installable_harnesses.iter().any(|id| id == harness) && host.is_some_and(SetupHost::is_online)
    }
    #[must_use] pub fn authable(features: &SetupFeatures, harness: &str, host: Option<&SetupHost>) -> bool => "The app can write a credential for `harness` on `host`." {
        features.harness_install && credential_family(harness).is_some() && host.is_some_and(|h| h.is_online() && h.sandbox_provider.is_none())
    }
    fn step_status(status_key: Option<&str>, availability: Option<&HarnessAvailability>) -> SetupStepStatus {
        let (Some(key), Some(a)) = (status_key, availability) else { return SetupStepStatus::Unknown; };
        lut! { key;
            "installed" if a.is_not_installed() => SetupStepStatus::Todo;
            "installed" => SetupStepStatus::Done;
            "authed" if matches!(a, HarnessAvailability::Ready | HarnessAvailability::TmuxUnavailable) => SetupStepStatus::Done;
            "authed" => SetupStepStatus::Todo;
            _ => SetupStepStatus::Unknown;
        }
    }
    fn done_detail(kind: &str) -> &'static str {
        lut! { kind; "install" => "Installed on the host."; "auth" => "Signed in on the host."; _ => "Done."; }
    }
    fn tmux_step() -> SetupStep {
        build! { SetupStep {
            kind: "tmux".to_owned(), title: format!("Install tmux {MIN_TMUX_VERSION} or newer"),
            detail: "Native terminals run in tmux on the host. On Linux, use your package manager. If Omnigent still can't find tmux after you install it, quit and reopen the Omnigent app.".to_owned(),
            action: "command".to_owned(), command: Some("brew install tmux".to_owned()), status_key: None,
        } }
    }
    #[must_use] pub fn setup_plan(definition: Option<&HarnessDefinition>, harness: &str, host: Option<&SetupHost>, features: &SetupFeatures) -> HarnessSetupPlan => "The setup checklist for `harness` on `host`." {
        let availability = host.and_then(|h| h.availability(harness));
        let mut steps: Vec<(SetupStep, SetupStepStatus)> = definition
            .map(|d| d.setup_steps.iter().map(|s| (s.clone(), step_status(s.status_key.as_deref(), availability))).collect())
            .unwrap_or_default();
        if availability == Some(&HarnessAvailability::TmuxUnavailable) { steps.push((tmux_step(), SetupStepStatus::Todo)); }
        if steps.iter().any(|(_, s)| *s != SetupStepStatus::Unknown) { steps.retain(|(_, s)| *s != SetupStepStatus::Unknown); }
        let (can_install, can_auth) = (installable(features, harness, host), authable(features, harness, host));
        let installed = steps.iter().all(|(s, st)| s.kind != "install" || *st == SetupStepStatus::Done);
        let resolved: Vec<ResolvedSetupStep> = steps.into_iter().map(|(mut step, status)| {
            let done = status == SetupStepStatus::Done;
            if !done && step.action == "install" && !can_install && step.command.is_none() {
                step.command = Some(HOST_SETUP_COMMAND.to_owned());
                "Run this on the host to install it.".clone_into(&mut step.detail);
            }
            let control = if done { SetupStepControl::None }
                else if step.action == "install" && can_install { SetupStepControl::Install }
                else if step.kind == "auth" && can_auth { SetupStepControl::Credential { enabled: installed } }
                else { step.command.clone().map_or(SetupStepControl::None, |command| SetupStepControl::Command { command }) };
            build! { ResolvedSetupStep { detail: choose! { done => done_detail(&step.kind).to_owned(); step.detail }, kind: step.kind, title: step.title, status, control, command: step.command } }
        }).collect();
        let all_done = !resolved.is_empty() && resolved.iter().all(|s| s.status == SetupStepStatus::Done);
        let actionable = resolved.iter().any(|s| s.control != SetupStepControl::None);
        build! { HarnessSetupPlan { harness: harness.to_owned(), needs_omni_setup: !all_done && !actionable, all_done, steps: resolved } }
    }
    pub fn credential_body(input: &CredentialInput) -> Result<Value, String> => "The `POST .../credential` body; `Err` with the reason when invalid.\n# Errors\nA user-facing reason; nothing should be sent." {
        let required = |v: &str, what: &str| { let t = v.trim(); choose! { t.is_empty() => Err(format!("Enter {what}.")); Ok(t.to_owned()) } };
        match input {
            CredentialInput::Key { secret } => Ok(json!({"kind": "key", "secret": required(secret, "an API key")?})),
            CredentialInput::Gateway { base_url, secret } => {
                let url = required(base_url, "the gateway URL")?;
                let parsed = url::Url::parse(&url).map_err(|_| "Enter a valid gateway URL.")?;
                if !matches!(parsed.scheme(), "http" | "https") { return Err("The gateway URL must start with http:// or https://.".to_owned()); }
                Ok(json!({"kind": "gateway", "base_url": url, "secret": required(secret, "the gateway API key")?}))
            }
            CredentialInput::Adopt { env_var } => Ok(json!({"kind": "adopt", "env_var": required(env_var, "the variable")?})),
        }
    }
    #[must_use] pub fn inventory(host: Option<&SetupHost>) -> Vec<InventoryRow> => "The Settings inventory for `host` (every harness, unreported ones neutral)." {
        INVENTORY.iter().map(|h| {
            let a = host.and_then(|host| host.availability(h.harness));
            let ready = a == Some(&HarnessAvailability::Ready);
            build! { InventoryRow { harness: *h, ready, status: a.map(HarnessAvailability::label), needs_setup: a.is_some() && !ready } }
        }).collect()
    }
    #[must_use] pub fn ordered_hosts(mut hosts: Vec<SetupHost>) -> Vec<SetupHost> => "The hosts Settings offers: online first, managed sandboxes last, in the server's order." {
        hosts.sort_by_key(|h| (!h.is_online(), h.sandbox_provider.is_some()));
        hosts
    }
    pub fn acknowledged_availability(value: &Value) -> Result<BTreeMap<String, HarnessAvailability>, String> => "The readiness map in an install or credential acknowledgement.\n# Errors\nA description when `configured_harnesses` is missing or not an object." {
        availability_map(as_object(value, "acknowledgement")?)?.ok_or_else(|| "`configured_harnesses` is missing".to_owned())
    }
}

#[cfg(test)]
#[path = "harness_setup_tests.rs"]
mod tests;
