//! Harness setup: what a harness needs on a host, and which steps this app can do for the user.

use serde_json::{Map, Value, json};

use crate::harness_accounts::{
    GatewayInferenceEntry, HarnessAccount, HarnessAccountEntry, account_entries, account_key,
    gateway_entries,
};
use crate::json::Obj;
use crate::macros::{build, choose, decode_obj, lut, methods, pub_consts, pub_enums, pub_structs};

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
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct HarnessAvailabilityEntry { pub harness: String, pub availability: HarnessAvailability }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SetupHost {
        pub host_id: String, pub name: String, pub status: String, pub sandbox_provider: Option<String>,
        pub harnesses: Option<Vec<HarnessAvailabilityEntry>>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub accounts: Option<Vec<HarnessAccountEntry>>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub gateway_inference: Option<Vec<GatewayInferenceEntry>>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub login_supported: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub accounts_supported: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ResolvedSetupStep {
        pub kind: String, pub title: String, pub detail: String, pub status: SetupStepStatus, pub control: SetupStepControl, pub command: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct HarnessSetupPlan { pub harness: String, pub steps: Vec<ResolvedSetupStep>, pub all_done: bool, pub needs_omni_setup: bool }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct DetectedCredential { pub family: String, pub source: String, pub env_var: Option<String> }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct HarnessSetupCatalog {
        pub harness_install: bool, pub installable_harnesses: Vec<String>,
        pub harnesses: Vec<HarnessDefinition>, pub hosts: Vec<SetupHost>,
    }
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
    }
}

impl HarnessDefinition {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one `/v1/harnesses` row.\n# Errors\nA description of the first field with the wrong shape." {
            let obj = Obj::of(value, "harness")?;
            let id = obj.req_str("id")?;
            let label = obj.str("label")?.unwrap_or_else(|| id.clone());
            decode_obj! { obj => Self { = id, = label, setup_steps: list("setup_steps", decode_step) } }
        }
    }
}

impl SetupHost {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one `GET /v1/hosts` row.\n# Errors\nA description of the first field with the wrong shape." {
            let obj = Obj::of(value, "host")?;
            decode_obj! { obj => Self {
                host_id: req_str, name: str_or, status: str_or, sandbox_provider: str,
                harnesses = availability_entries(obj.0)?, accounts = account_entries(obj.0)?,
                gateway_inference = gateway_entries(obj.0)?,
                login_supported: bool("harness_login_supported"),
                accounts_supported: bool("harness_accounts_supported"),
            } }
        }
        #[must_use] pub fn is_online(&self) -> bool => "Online." { self.status == "online" }
        #[must_use] pub fn availability(&self, harness: &str) -> Option<&HarnessAvailability> => "What the host reports for `harness`." { self.harnesses.as_ref()?.iter().find(|e| e.harness == harness).map(|e| &e.availability) }
        #[must_use] pub fn account(&self, harness: &str) -> Option<&HarnessAccount> => "The account `harness` is signed in with." { let key = account_key(harness); self.accounts.as_ref()?.iter().find(|e| e.key == key).map(|e| &e.account) }
        #[must_use] pub fn gateway(&self, harness: &str) -> Option<bool> => "Whether `harness`'s inference goes through a gateway; `None` when unknown." { self.gateway_inference.as_ref()?.iter().find(|e| e.harness == harness).map(|e| e.enabled) }
    }
}

impl DetectedCredential {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one `credentials[]` row.\n# Errors\nA description of the first field with the wrong shape." {
            let obj = Obj::of(value, "credential")?;
            decode_obj! { obj => Self { family: str_or, source: str_or, env_var: str } }
        }
    }
}

impl HarnessSetupCatalog {
    methods! {
        pub fn from_info(value: &Value) -> Result<Self, String> => "Decodes the setup fields of a `/v1/info` body; missing fields mean unsupported.\n# Errors\nA description of the first field with the wrong shape." {
            let obj = Obj::of(value, "/v1/info")?;
            let harness_install = obj.obj("features")?.and_then(|f| f.get("harness_install")).and_then(Value::as_bool).unwrap_or(false);
            let installable_harnesses = obj.opt_arr("installable_harnesses")?.map(|ids| ids.iter().filter_map(Value::as_str).map(str::to_owned).collect()).unwrap_or_default();
            Ok(Self { harness_install, installable_harnesses, ..Self::default() })
        }
        #[must_use] pub fn definition(&self, harness: &str) -> Option<&HarnessDefinition> => "The definition of `harness`." { self.harnesses.iter().find(|d| d.id == harness) }
        #[must_use] pub fn host(&self, host_id: &str) -> Option<&SetupHost> => "The host `host_id`." { self.hosts.iter().find(|h| h.host_id == host_id) }
        #[must_use] pub fn installable(&self, harness: &str, host: Option<&SetupHost>) -> bool => "The server installs `harness` on `host` from the app." {
            self.harness_install && self.installable_harnesses.iter().any(|id| id == harness) && host.is_some_and(SetupHost::is_online)
        }
        #[must_use] pub fn authable(&self, harness: &str, host: Option<&SetupHost>) -> bool => "The app can write a credential for `harness` on `host`." {
            self.harness_install && credential_family(harness).is_some() && host.is_some_and(|h| h.is_online() && h.sandbox_provider.is_none())
        }
        #[must_use] pub fn setup_plan(&self, definition: Option<&HarnessDefinition>, harness: &str, host: Option<&SetupHost>) -> HarnessSetupPlan => "The setup checklist for `harness` on `host`." {
            let availability = host.and_then(|h| h.availability(harness));
            let mut steps: Vec<(SetupStep, SetupStepStatus)> = definition
                .map(|d| d.setup_steps.iter().map(|s| (s.clone(), step_status(s.status_key.as_deref(), availability))).collect())
                .unwrap_or_default();
            if availability == Some(&HarnessAvailability::TmuxUnavailable) { steps.push((tmux_step(), SetupStepStatus::Todo)); }
            if steps.iter().any(|(_, s)| *s != SetupStepStatus::Unknown) { steps.retain(|(_, s)| *s != SetupStepStatus::Unknown); }
            let (can_install, can_auth) = (self.installable(harness, host), self.authable(harness, host));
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

methods! {
    pub fn availability_entries(object: &Map<String, Value>) -> Result<Option<Vec<HarnessAvailabilityEntry>>, String> => "Decodes a `configured_harnesses` object; `None` when absent or null.\n# Errors\nA description when it is not an object." {
        Ok(Obj(object).obj("configured_harnesses")?.map(|h| h.0.iter().map(|(n, v)| HarnessAvailabilityEntry { harness: n.clone(), availability: HarnessAvailability::from_value(v) }).collect()))
    }
    pub fn harness_definitions(value: &Value) -> Result<Vec<HarnessDefinition>, String> => "The definitions in a `GET /v1/harnesses` body.\n# Errors\nA description of the first field with the wrong shape." {
        let obj = Obj::of(value, "/v1/harnesses")?;
        let mut definitions = obj.req_list("data", HarnessDefinition::from_value)?;
        for (id, steps) in obj.obj("setup_steps")?.into_iter().flat_map(|s| s.0.iter()) {
            let steps = steps.as_array().ok_or_else(|| format!("`setup_steps.{id}` is not a list"))?.iter().map(decode_step).collect::<Result<Vec<_>, _>>()?;
            match definitions.iter_mut().find(|d| d.id == *id) {
                Some(d) => d.setup_steps = steps,
                None => definitions.push(HarnessDefinition { id: id.clone(), label: crate::config::session::harness_label(Some(id)), setup_steps: steps }),
            }
        }
        Ok(definitions)
    }
    fn decode_step(value: &Value) -> Result<SetupStep, String> {
        let obj = Obj::of(value, "setup step")?;
        decode_obj! { obj => SetupStep { kind: req_str, title: str_or, detail: str_or, action: str_or, command: str, status_key: str } }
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
    #[must_use] pub fn ordered_hosts(mut hosts: Vec<SetupHost>) -> Vec<SetupHost> => "The hosts Settings offers: online first, managed sandboxes last, in the server's order." {
        hosts.sort_by_key(|h| (!h.is_online(), h.sandbox_provider.is_some()));
        hosts
    }
    pub fn acknowledged_availability(value: &Value) -> Result<Vec<HarnessAvailabilityEntry>, String> => "The readiness entries in an install or credential acknowledgement.\n# Errors\nA description when `configured_harnesses` is missing or not an object." {
        availability_entries(Obj::of(value, "acknowledgement")?.0)?.ok_or_else(|| "`configured_harnesses` is missing".to_owned())
    }
}

#[cfg(test)]
#[path = "harness_setup_tests.rs"]
mod tests;
