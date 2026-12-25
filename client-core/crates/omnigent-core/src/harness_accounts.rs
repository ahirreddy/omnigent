//! Fixing a harness beyond first setup.

use std::collections::BTreeMap;

use serde_json::{Map, Value};

use crate::client::json::{as_object, opt_array, opt_bool, opt_object, opt_str, req_str};
use crate::harness_setup::{HarnessAvailability, SetupFeatures, SetupHost, availability_map};
use crate::macros::{build, choose, fmt, lut, methods, pub_enums, pub_structs};

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "HarnessAccountProvider"))] pub struct AccountProvider { pub id: String, pub label: String, pub auth_type: String }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct HarnessAccount { pub kind: String, pub email: Option<String>, pub org: Option<String>, pub plan: Option<String>, pub providers: Vec<AccountProvider>, pub expired: bool }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct CredentialSummary { pub label: String, pub description: String, pub warning: bool, pub action: Option<CredentialAction> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "HarnessDetailWarning"))] pub struct HarnessWarning { pub message: String, pub action_label: String, pub mode: FixMode }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct HarnessDetail { pub ready: bool, pub status: Option<String>, pub can_fix: bool, pub mode: FixMode, pub warning: Option<HarnessWarning>, pub credential: CredentialSummary }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct InstallOutcome { pub snapshot: HostSnapshot, pub version: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "HarnessLoginStart"))] pub struct LoginStart { pub login_id: String, pub verification_url: String, pub user_code: String, pub expires_at: i64 }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct LoginStatus { pub state: LoginState, pub error: Option<String>, pub snapshot: HostSnapshot }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct HostSnapshot { pub harnesses: Option<BTreeMap<String, HarnessAvailability>>, pub accounts: Option<BTreeMap<String, HarnessAccount>>, pub gateway_inference: Option<BTreeMap<String, bool>> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct HarnessStartup { pub command: String, pub found: bool, pub source: String, pub args: Option<Vec<String>>, pub arg_count: u64, pub environment: Option<Vec<(String, String)>>, pub inherits_environment: bool, pub unset: Vec<String>, pub host_outdated: bool }
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "HarnessFixMode"))] pub enum FixMode { Install, Update, Reconfigure, Switch }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "HarnessCredentialAction"))] pub enum CredentialAction { SwitchAccount, SignInAgain, Reconfigure }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "HarnessLoginStartOutcome"))] pub enum LoginStartOutcome {
        Started(#[cfg_attr(feature = "uniffi", uniffi(name = "login"))] LoginStart),
        Busy { login_id: String },
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "HarnessLoginState"))] pub enum LoginState { Pending, Succeeded, Failed, Cancelled, Expired }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum StartupRead { Loaded(HarnessStartup), NotReported, HostOutdated }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum CommandSource { Environment, Config, Default }
}

impl HarnessAccount {
    methods! {
        /// Decodes one account.
        /// # Errors
        /// A description of the first field with the wrong shape.
        pub fn from_value(value: &Value) -> Result<Self, String> {
            let object = as_object(value, "harness account")?;
            let providers = opt_array(object, "providers")?.map(|rows| rows.iter().map(|row| {
                let r = as_object(row, "provider")?;
                Ok(build! { AccountProvider { id: opt_str(r, "id")?.unwrap_or_default(), label: opt_str(r, "label")?.unwrap_or_default(), auth_type: opt_str(r, "auth_type")?.unwrap_or_default() } })
            }).collect::<Result<Vec<_>, String>>()).transpose()?.unwrap_or_default();
            Ok(build! { Self {
                kind: opt_str(object, "kind")?.unwrap_or_else(|| "unknown".to_owned()),
                email: non_empty(opt_str(object, "email")?), org: non_empty(opt_str(object, "org")?), plan: non_empty(opt_str(object, "plan")?),
                providers, expired: opt_bool(object, "expired")?.unwrap_or(false),
            } })
        }
        #[must_use] pub fn details(&self) -> String => "`email · org · plan`, or `Signed in` with none." {
            joined(&[&self.email, &self.org, &self.plan]).unwrap_or_else(|| "Signed in".to_owned())
        }
        #[must_use] pub fn identity(&self) -> Option<String> => "`email · plan`." { joined(&[&self.email, &self.plan]) }
    }
}

impl LoginStart {
    methods! {
        /// Decodes a start response; the verification link must be `https`.
        /// # Errors
        /// A description of the first missing field, or of an unsafe link.
        pub fn from_value(value: &Value) -> Result<Self, String> {
            let object = as_object(value, "login")?;
            let verification_url = req_str(object, "verification_url")?;
            if !is_secure_link(&verification_url) { return Err("the host returned an invalid sign-in link".to_owned()); }
            Ok(build! { Self {
                login_id: req_str(object, "login_id")?, verification_url, user_code: req_str(object, "user_code")?,
                expires_at: object.get("expires_at").and_then(Value::as_i64).ok_or("`expires_at` is missing")?,
            } })
        }
    }
}

impl LoginStatus {
    methods! {
        /// Decodes a status.
        /// # Errors
        /// A description of the first field with the wrong shape.
        pub fn from_value(value: &Value) -> Result<Self, String> {
            let object = as_object(value, "login status")?;
            let state = lut! { req_str(object, "status")?.as_str();
                "pending" => LoginState::Pending; "succeeded" => LoginState::Succeeded;
                "cancelled" => LoginState::Cancelled; "expired" => LoginState::Expired; _ => LoginState::Failed;
            };
            Ok(build! { Self { state, error: non_empty(opt_str(object, "error")?), snapshot: HostSnapshot::from_object(object)? } })
        }
    }
}

impl HostSnapshot {
    methods! {
        /// Decodes the readiness fields of a response object.
        /// # Errors
        /// A description of the first field with the wrong shape.
        pub fn from_object(object: &Map<String, Value>) -> Result<Self, String> {
            Ok(build! { Self { harnesses: availability_map(object)?, accounts: account_map(object)?, gateway_inference: gateway_map(object)? } })
        }
        pub fn apply(&self, host: &mut SetupHost) => "Applies what was reported to `host`." {
            if let Some(h) = &self.harnesses { host.harnesses = Some(h.clone()); }
            if let Some(a) = &self.accounts { host.accounts = Some(a.clone()); }
            if let Some(g) = &self.gateway_inference { host.gateway_inference = Some(g.clone()); }
        }
        #[must_use] pub fn is_ready(&self, harness: &str) -> bool => "Whether `harness` is ready in this snapshot." {
            self.harnesses.as_ref().and_then(|m| m.get(harness)).is_some_and(|a| *a == HarnessAvailability::Ready)
        }
    }
}

impl HarnessStartup {
    methods! {
        /// Decodes a startup response for `harness` on `host_name`.
        /// # Errors
        /// A description of the first field with the wrong shape.
        pub fn from_value(value: &Value, harness: &str, host_name: &str) -> Result<Self, String> {
            let object = as_object(value, "startup")?;
            let (command, resolved) = (req_str(object, "command")?, non_empty(opt_str(object, "resolved_path")?));
            let source = lut! { opt_str(object, "command_source")?.as_deref();
                Some("env") => CommandSource::Environment; Some("config") => CommandSource::Config; _ => CommandSource::Default;
            };
            let str_list = |arr: &[Value]| arr.iter().filter_map(Value::as_str).map(str::to_owned).collect::<Vec<_>>();
            let (environment, configured_args) = (opt_object(object, "environment")?, opt_array(object, "configured_args")?.map(|v| str_list(v)));
            Ok(build! { Self {
                found: resolved.is_some(), command: resolved.unwrap_or(command), source: source_text(source, harness, host_name),
                args: opt_array(object, "args")?.map(|v| str_list(v)),
                arg_count: object.get("arg_count").and_then(Value::as_u64).unwrap_or(0),
                environment: environment.and_then(|e| e.get("variables")).and_then(Value::as_object).map(|vars| {
                    vars.iter().map(|(n, v)| (n.clone(), v.as_str().unwrap_or_default().to_owned())).collect()
                }),
                inherits_environment: environment.and_then(|e| e.get("inherit")).and_then(Value::as_bool).unwrap_or(true),
                unset: environment.and_then(|e| e.get("unset")).and_then(Value::as_array).map(|v| str_list(v)).unwrap_or_default(),
                host_outdated: environment.is_none() && configured_args.is_none(),
            } })
        }
    }
}

methods! {
    fn non_empty(value: Option<String>) -> Option<String> { value.filter(|t| !t.trim().is_empty()) }
    fn joined(parts: &[&Option<String>]) -> Option<String> {
        let parts: Vec<&str> = parts.iter().filter_map(|p| p.as_deref()).collect();
        (!parts.is_empty()).then(|| parts.join(" \u{b7} "))
    }
    /// A `harness_accounts` object; `None` when absent or null.
    /// # Errors
    /// A description when it or an account has the wrong shape.
    pub fn account_map(object: &Map<String, Value>) -> Result<Option<BTreeMap<String, HarnessAccount>>, String> {
        opt_object(object, "harness_accounts")?.map(|a| a.iter().map(|(k, v)| Ok((k.clone(), HarnessAccount::from_value(v)?))).collect()).transpose()
    }
    /// A `gateway_inference` object; `None` when absent or null.
    /// # Errors
    /// A description when it is not an object.
    pub fn gateway_map(object: &Map<String, Value>) -> Result<Option<BTreeMap<String, bool>>, String> {
        Ok(opt_object(object, "gateway_inference")?.map(|m| m.iter().filter_map(|(k, v)| v.as_bool().map(|f| (k.clone(), f))).collect()))
    }
    #[must_use] pub fn account_key(harness: &str) -> String => "The key a harness's account and login routes use." {
        lut! { harness;
            "native-antigravity" | "agy-native" | "native-agy" => "antigravity";
            other => other.strip_suffix("-native").or_else(|| other.strip_prefix("native-")).unwrap_or(other);
        }.to_owned()
    }
    #[must_use] pub const fn fix_mode(availability: Option<&HarnessAvailability>) -> FixMode => "The fix for a harness that is not ready." {
        lut! { availability;
            Some(HarnessAvailability::VersionTooLow) => FixMode::Update;
            Some(HarnessAvailability::BinaryMissing | HarnessAvailability::NotConfigured) => FixMode::Install;
            _ => FixMode::Reconfigure;
        }
    }
    #[must_use] pub fn can_switch_account(host: &SetupHost, harness: &str) -> bool => "Whether the host can sign the harness out and in again from the app." {
        if !host.login_supported { return false; }
        let (key, kind) = (account_key(harness), host.account(harness).map(|a| a.kind.as_str()));
        (key == "codex" && kind == Some("chatgpt")) || (key == "claude" && kind == Some("subscription"))
    }
    #[must_use] pub fn supports_device_login(host: &SetupHost, harness: &str) -> bool => "Whether the app can run Codex's device-code sign-in on the host." {
        host.login_supported && account_key(harness) == "codex"
    }
    #[must_use] pub fn personal_login_command(harness: &str, configured: Option<&str>, email: Option<&str>) -> Option<String> => "Personal subscription sign-in command on the host." {
        let key = account_key(harness);
        let command = lut! { key.as_str();
            "codex" => "codex login --device-auth".to_owned();
            "claude" => configured.unwrap_or("claude auth login --claudeai").to_owned();
            "pi" => return None;
            _ => configured?.to_owned();
        };
        match email.map(str::trim).filter(|e| !e.is_empty()) {
            Some(e) if key == "claude" => Some(fmt! { "{command} --email {}", shell_argument(e) }),
            _ => Some(command),
        }
    }
    #[must_use] pub fn shell_argument(value: &str) -> String => "`value` as one POSIX shell word." {
        let safe = !value.is_empty() && value.chars().all(|c| c.is_ascii_alphanumeric() || "@._+-".contains(c));
        choose! { safe => value.to_owned(); fmt! { "'{}'", value.replace('\'', r#"'"'"'"#) } }
    }
    #[must_use] pub fn harness_detail(host: &SetupHost, harness: &str, name: &str, features: &SetupFeatures) -> HarnessDetail => "The details of `harness` on `host`." {
        let availability = host.availability(harness);
        let (ready, needs_auth, mode) = (availability == Some(&HarnessAvailability::Ready), availability == Some(&HarnessAvailability::NeedsAuth), fix_mode(availability));
        let can_fix = features.harness_install && host.is_online() && host.sandbox_provider.is_none();
        let installable = crate::harness_setup::installable(features, harness, Some(host));
        let expired = needs_auth && host.account(harness).is_some_and(|a| a.expired);
        let action = if ready && can_fix && can_switch_account(host, harness) { Some(CredentialAction::SwitchAccount) }
            else if expired && can_fix { Some(CredentialAction::SignInAgain) }
            else if needs_auth && can_fix { Some(CredentialAction::Reconfigure) }
            else { None };
        let warning = (availability.is_some() && !ready && !needs_auth)
            .then(|| warning(availability.unwrap_or(&HarnessAvailability::NotConfigured), mode, installable, name, &host.name));
        let status = availability.map(|a| if ready {
            configured_account_label(host, harness).map_or_else(|| "Configured".to_owned(), |l| fmt! { "Configured \u{b7} {l}" })
        } else { a.label() });
        let credential = build! { CredentialSummary { action, ..credential_summary(host, harness, name, needs_auth, expired) } };
        build! { HarnessDetail { ready, status, can_fix, mode, warning, credential } }
    }
    fn warning(availability: &HarnessAvailability, mode: FixMode, installable: bool, name: &str, host_name: &str) -> HarnessWarning {
        let message = lut! { (availability, mode);
            (HarnessAvailability::Other { .. }, _) => fmt! { "{name} isn\u{2019}t working on {host_name}. Run setup again to fix it." };
            (HarnessAvailability::TmuxUnavailable, _) => fmt! { "{name} needs tmux on {host_name}, so new sessions can\u{2019}t use {name}." };
            (_, FixMode::Update) => fmt! { "{name} is out of date on {host_name}. Update it so new sessions can use {name}." };
            _ => fmt! { "{name} isn\u{2019}t set up on {host_name}, so new sessions can\u{2019}t use {name}." };
        };
        let action_label = lut! { mode; _ if !installable => "Set Up"; FixMode::Update => "Update"; FixMode::Install => "Install"; FixMode::Reconfigure | FixMode::Switch => "Reconfigure"; };
        build! { HarnessWarning { message, action_label: action_label.to_owned(), mode } }
    }
    fn credential_summary(host: &SetupHost, harness: &str, name: &str, needs_auth: bool, expired: bool) -> CredentialSummary {
        let (label, description) = if expired {
            ("Sign-in expired".to_owned(), fmt! { "{} \u{2014} new sessions on {} can\u{2019}t use {name} until you sign in again.", host.account(harness).map(HarnessAccount::details).unwrap_or_default(), host.name })
        } else if needs_auth {
            ("Not signed in".to_owned(), missing_credential_copy(harness, name, &host.name))
        } else { presented_credential(host, harness) };
        build! { CredentialSummary { label, description, warning: needs_auth, action: None } }
    }
    fn provider_details(account: &HarnessAccount) -> String {
        if account.providers.is_empty() { return "No providers configured".to_owned(); }
        account.providers.iter().map(|p| {
            let auth = p.auth_type.replace('_', " ");
            fmt! { "{} ({})", p.label, choose! { auth == "api key" => "API key"; auth.as_str() } }
        }).collect::<Vec<_>>().join(" \u{b7} ")
    }
    #[must_use] pub fn missing_credential_copy(harness: &str, name: &str, host_name: &str) -> String => "The missing-credential line for `harness` on `host_name`." {
        let cred = lut! { account_key(harness).as_str();
            "codex" => "ChatGPT account or API key";
            "claude" => "Claude subscription or API key";
            _ if crate::harness_setup::credential_family(harness).is_some() => "API key or gateway credential";
            _ => "credentials";
        };
        fmt! { "No {cred} on {host_name}, so new sessions can\u{2019}t use {name}." }
    }
    #[must_use] pub fn busy_login_id(value: &Value) -> Option<String> => "The login id in a `409 login_busy` body." {
        let nested = value.get("error").filter(|e| e.is_object());
        let field = |k: &str| nested.and_then(|e| e.get(k)).or_else(|| value.get(k)).and_then(Value::as_str).map(str::to_owned);
        (field("code").as_deref() == Some("login_busy")).then(|| field("login_id")).flatten().filter(|id| !id.is_empty())
    }
    fn is_secure_link(value: &str) -> bool {
        value.strip_prefix("https://").and_then(|r| r.split(['/', '?', '#']).next()).is_some_and(|h| !h.is_empty())
    }
    fn source_text(source: CommandSource, harness: &str, host_name: &str) -> String {
        lut! { source;
            CommandSource::Environment => fmt! { "From OMNIGENT_{}_PATH on {host_name}.", harness.strip_suffix("-native").unwrap_or(harness).to_uppercase() };
            CommandSource::Config => fmt! { "From harness.{harness} in ~/.omnigent/config.yaml on {host_name}." };
            CommandSource::Default => fmt! { "Default command on {host_name}." };
        }
    }
}

fn presented_credential(host: &SetupHost, harness: &str) -> (String, String) {
    if host.gateway(harness) == Some(true) {
        return (
            "Isaac".to_owned(),
            "Databricks-managed credential via the Unity Gateway".to_owned(),
        );
    }
    lut! { host.account(harness);
        Some(a) if a.kind == "providers" => ("Providers".to_owned(), provider_details(a));
        Some(a) if a.kind == "api_key" => ("API key".to_owned(), "Uses an API key configured on this host".to_owned());
        Some(a) if a.kind == "chatgpt" || a.kind == "subscription" => ("Personal subscription".to_owned(), a.details());
        _ => ("Signed in".to_owned(), "Uses the harness\u{2019}s own login on this host".to_owned());
    }
}

/// The account a ready harness uses, for its status line.
#[must_use]
pub fn configured_account_label(host: &SetupHost, harness: &str) -> Option<String> {
    if host.gateway(harness) == Some(true) {
        return Some("Isaac".to_owned());
    }
    let account = host.account(harness)?;
    if account.kind == "providers" {
        let labels: Vec<&str> = account.providers.iter().map(|p| p.label.as_str()).collect();
        return (!labels.is_empty()).then(|| labels.join(", "));
    }
    account.identity()
}

#[cfg(test)]
#[path = "harness_accounts_tests.rs"]
mod tests;
