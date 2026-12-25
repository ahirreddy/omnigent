//! Default policies from the policy registry, and member invites.

use std::collections::BTreeMap;

use serde_json::{Map, Value, json};

use super::json::Obj;
use super::requests::bad_request;
use super::server_admin::DefaultPolicy;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PolicyParamKind => "How a policy parameter is edited and coerced." {
        Text, Integer, Number, Boolean, Choice, List, MultiChoice, Object,
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PolicyParam => "One parameter of a factory policy." {
        pub key: String, pub kind: PolicyParamKind, pub description: Option<String>,
        pub default_value: String, pub options: Vec<String>, pub required: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct PolicyRegistryEntry => "A built-in policy handler (`GET /v1/policy-registry`)." {
        pub handler: String, pub name: String, pub description: String,
        pub is_factory: bool, pub params: Vec<PolicyParam>,
    }
}

/// The name the add form suggests for `entry`: its display name in `snake_case`, as the web.
#[must_use]
pub fn suggested_policy_name(entry: &PolicyRegistryEntry) -> String {
    entry
        .name
        .to_lowercase()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join("_")
}

fn default_text(value: Option<&Value>) -> String {
    match value {
        None | Some(Value::Null) => String::new(),
        Some(Value::String(text)) => text.clone(),
        Some(Value::Array(items)) => items
            .iter()
            .map(|item| {
                item.as_str()
                    .map_or_else(|| item.to_string(), str::to_owned)
            })
            .collect::<Vec<_>>()
            .join(", "),
        Some(other) => other.to_string(),
    }
}

fn string_options(value: Option<&Value>) -> Vec<String> {
    value
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect()
        })
        .unwrap_or_default()
}

fn param_from(key: &str, schema: &Value, required: &[String]) -> Result<PolicyParam, String> {
    let obj = Obj::of(schema, key)?;
    let schema_type = obj.str("type")?;
    let choices = string_options(obj.get("enum"));
    let item_choices = obj
        .obj("items")?
        .map(|items| string_options(items.get("enum")))
        .unwrap_or_default();
    let (kind, options) = match schema_type.as_deref() {
        Some("integer") => (PolicyParamKind::Integer, Vec::new()),
        Some("number") => (PolicyParamKind::Number, Vec::new()),
        Some("boolean") => (PolicyParamKind::Boolean, Vec::new()),
        Some("object") => (PolicyParamKind::Object, Vec::new()),
        Some("array") if !item_choices.is_empty() => (PolicyParamKind::MultiChoice, item_choices),
        Some("array") => (PolicyParamKind::List, Vec::new()),
        _ if !choices.is_empty() => (PolicyParamKind::Choice, choices),
        _ => (PolicyParamKind::Text, Vec::new()),
    };
    decode_obj! { obj => PolicyParam {
        key = key.to_owned(), = kind, description: str,
        default_value = default_text(obj.get("default")), = options,
        required = required.iter().any(|name| name == key),
    }}
}

fn entry_from(value: &Value) -> Result<PolicyRegistryEntry, String> {
    let obj = Obj::of(value, "policy registry entry")?;
    let mut params = Vec::new();
    if let Some(schema) = obj.obj("params_schema")? {
        let required = string_options(schema.get("required"));
        if let Some(properties) = schema.obj("properties")? {
            for (key, property) in properties.0 {
                params.push(param_from(key, property, &required)?);
            }
        }
    }
    decode_obj! { obj => PolicyRegistryEntry {
        handler: req_str, name: req_str, description: str_or,
        is_factory = obj.str("kind")?.as_deref() == Some("factory"), = params,
    }}
}

/// The form's `values` as `factory_params`, by each parameter's kind.
pub fn coerce_policy_params(
    params: &[PolicyParam],
    values: &BTreeMap<String, String>,
) -> Result<Map<String, Value>, String> {
    let mut coerced = Map::new();
    for param in params {
        let Some(raw) = values.get(&param.key).map(|raw| raw.trim()) else {
            continue;
        };
        if raw.is_empty() {
            continue;
        }
        let key = &param.key;
        let value = match param.kind {
            PolicyParamKind::Integer => raw
                .parse::<i64>()
                .map(Value::from)
                .map_err(|_| format!("{key} must be an integer, e.g. 20"))?,
            PolicyParamKind::Number => raw
                .parse::<f64>()
                .ok()
                .filter(|number| number.is_finite())
                .map(Value::from)
                .ok_or_else(|| format!("{key} must be a number, e.g. 0.5"))?,
            PolicyParamKind::Boolean => Value::Bool(raw == "true"),
            PolicyParamKind::List | PolicyParamKind::MultiChoice => Value::Array(
                raw.split(',')
                    .map(str::trim)
                    .filter(|item| !item.is_empty())
                    .map(|item| Value::String(item.to_owned()))
                    .collect(),
            ),
            PolicyParamKind::Object => match serde_json::from_str::<Value>(raw) {
                Ok(object @ Value::Object(_)) => object,
                Ok(_) => {
                    return Err(format!(
                        r#"{key} must be a JSON object, e.g. {{"web_search": 10}}"#
                    ));
                }
                Err(_) => {
                    return Err(format!(
                        r#"{key} must be valid JSON, e.g. {{"web_search": 10}}"#
                    ));
                }
            },
            PolicyParamKind::Text | PolicyParamKind::Choice => Value::String(raw.to_owned()),
        };
        coerced.insert(key.clone(), value);
    }
    Ok(coerced)
}

impl<T: HttpTransport> ClientCore<T> {
    /// The built-in policy handlers (`GET /v1/policy-registry`), in server order.
    pub async fn policy_registry(&self) -> Result<Vec<PolicyRegistryEntry>, SessionError> {
        self.get_list("/v1/policy-registry", &[], "data", entry_from)
            .await
    }

    /// Adds `entry` as a server-wide default policy named `name` (`POST /v1/policies`), with the form's parameter `values` coerced by [`coerce_policy_params`].
    pub async fn add_default_policy(
        &self,
        entry: &PolicyRegistryEntry,
        name: &str,
        values: &BTreeMap<String, String>,
    ) -> Result<DefaultPolicy, SessionError> {
        let name = name.trim();
        if name.is_empty() {
            return Err(bad_request("Name the policy."));
        }
        let factory_params = entry
            .is_factory
            .then(|| coerce_policy_params(&entry.params, values).map_err(bad_request))
            .transpose()?
            .map(Value::Object);
        let body = json_map!(
            "name" => name, "type" => "python", "handler" => entry.handler;
            "factory_params" => factory_params,
        );
        self.write_acked(
            "POST",
            "/v1/policies",
            &body,
            super::server_admin::policy_from,
        )
        .await
    }

    /// Mints a single-use invite link for a new password account (`POST /auth/invite`, admins on accounts servers), on the connected server's address as the web rebases it.
    pub async fn invite_member(&self, is_admin: bool) -> Result<MemberInvite, SessionError> {
        let base = self
            .connected_server()
            .ok_or(SessionError::NotConnected)?
            .base_url;
        self.write_acked(
            "POST",
            "/auth/invite",
            &json!({"is_admin": is_admin}),
            |reply| invite_from(reply, &base),
        )
        .await
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct MemberInvite => "A minted invite (`POST /auth/invite`)." {
        pub url: String, pub expires_at: Option<i64>, pub is_admin: bool,
    }
}

/// Decodes an invite reply, building the register link on `base_url`.
pub fn invite_from(value: &Value, base_url: &str) -> Result<MemberInvite, String> {
    let obj = Obj::of(value, "invite")?;
    let token = obj.req_str("token")?;
    if token.is_empty() {
        return Err("`token` is empty".to_owned());
    }
    let encoded: String = url::form_urlencoded::byte_serialize(token.as_bytes()).collect();
    Ok(MemberInvite {
        url: format!(
            "{}/register?invite={encoded}",
            base_url.trim_end_matches('/')
        ),
        expires_at: obj.get("expires_at").and_then(Value::as_i64),
        is_admin: obj
            .get("is_admin")
            .and_then(Value::as_bool)
            .unwrap_or(false),
    })
}

#[cfg(test)]
#[path = "policy_registry_tests.rs"]
mod tests;
