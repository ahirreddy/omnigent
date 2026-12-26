//! Harness accounts and device sign-in.

use std::collections::BTreeMap;

use serde_json::{Map, Value};

use crate::client::json::{as_object, opt_array, opt_bool, opt_object, opt_str, req_str};
use crate::harness_setup::{HarnessAvailability, SetupHost, availability_map};
use crate::macros::{build, lut, methods, pub_enums, pub_structs};

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "HarnessAccountProvider"))] pub struct AccountProvider { pub id: String, pub label: String, pub auth_type: String }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct HarnessAccount { pub kind: String, pub email: Option<String>, pub org: Option<String>, pub plan: Option<String>, pub providers: Vec<AccountProvider>, pub expired: bool }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "HarnessLoginStart"))] pub struct LoginStart { pub login_id: String, pub verification_url: String, pub user_code: String, pub expires_at: i64 }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct LoginStatus { pub state: LoginState, pub error: Option<String>, pub snapshot: HostSnapshot }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct HostSnapshot { pub harnesses: Option<BTreeMap<String, HarnessAvailability>>, pub accounts: Option<BTreeMap<String, HarnessAccount>>, pub gateway_inference: Option<BTreeMap<String, bool>> }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "HarnessLoginStartOutcome"))] pub enum LoginStartOutcome {
        Started(#[cfg_attr(feature = "uniffi", uniffi(name = "login"))] LoginStart),
        Busy { login_id: String },
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "HarnessLoginState"))] pub enum LoginState { Pending, Succeeded, Failed, Cancelled, Expired }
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
    #[must_use] pub fn supports_device_login(host: &SetupHost, harness: &str) -> bool => "Whether the app can run Codex's device-code sign-in on the host." {
        host.login_supported && account_key(harness) == "codex"
    }
    #[must_use] pub fn personal_login_command(harness: &str, configured: Option<&str>) -> Option<String> => "Personal subscription sign-in command on the host." {
        let key = account_key(harness);
        let command = lut! { key.as_str();
            "codex" => "codex login --device-auth".to_owned();
            "claude" => configured.unwrap_or("claude auth login --claudeai").to_owned();
            "pi" => return None;
            _ => configured?.to_owned();
        };
        Some(command)
    }
    #[must_use] pub fn busy_login_id(value: &Value) -> Option<String> => "The login id in a `409 login_busy` body." {
        let nested = value.get("error").filter(|e| e.is_object());
        let field = |k: &str| nested.and_then(|e| e.get(k)).or_else(|| value.get(k)).and_then(Value::as_str).map(str::to_owned);
        (field("code").as_deref() == Some("login_busy")).then(|| field("login_id")).flatten().filter(|id| !id.is_empty())
    }
    fn is_secure_link(value: &str) -> bool {
        value.strip_prefix("https://").and_then(|r| r.split(['/', '?', '#']).next()).is_some_and(|h| !h.is_empty())
    }
}

#[cfg(test)]
#[path = "harness_accounts_tests.rs"]
mod tests;
