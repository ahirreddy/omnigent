//! Default policies from the policy registry, and member invites.

use std::collections::BTreeMap;

use serde_json::{Map, Value, json};

use super::json::{as_object, opt_object, opt_str, req_str};
use super::requests::bad_request;
use super::server_admin::DefaultPolicy;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::{pub_enums, pub_structs};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PolicyParamKind => "How a parameter is edited and coerced." {
        Text => "Free text, sent as typed (`string` and unknown schema types).",
        Integer => "A whole number.",
        Number => "Any number.",
        Boolean => "`true` or `false`.",
        Choice => "One of [`PolicyParam::options`].",
        List => "A comma-separated list.",
        MultiChoice => "Any of [`PolicyParam::options`], comma-separated.",
        Object => "A JSON object.",
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PolicyParam => "One parameter of a factory policy." {
        pub key: String => "The parameter name.",
        pub kind: PolicyParamKind => "How it is edited.",
        pub description: Option<String> => "The schema's description.",
        pub default_value: String => "The schema default as form text (`true`, `a, b`, `{\"x\": 1}`); empty when none.",
        pub options: Vec<String> => "The allowed values of a choice.",
        pub required: bool => "The schema lists it as required.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct PolicyRegistryEntry => "A built-in policy handler (`GET /v1/policy-registry`)." {
        pub handler: String => "The handler path, which identifies it.",
        pub name: String => "Display name.",
        pub description: String => "What it does.",
        pub is_factory: bool => "A factory takes parameters (`factory_params`); a callable takes none.",
        pub params: Vec<PolicyParam> => "The parameters, by name.",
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
    let object = as_object(schema, key)?;
    let schema_type = opt_str(object, "type")?;
    let choices = string_options(object.get("enum"));
    let item_choices = opt_object(object, "items")?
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
    Ok(PolicyParam {
        key: key.to_owned(),
        kind,
        description: opt_str(object, "description")?,
        default_value: default_text(object.get("default")),
        options,
        required: required.iter().any(|name| name == key),
    })
}

fn entry_from(value: &Value) -> Result<PolicyRegistryEntry, String> {
    let object = as_object(value, "policy registry entry")?;
    let mut params = Vec::new();
    if let Some(schema) = opt_object(object, "params_schema")? {
        let required: Vec<String> = string_options(schema.get("required"));
        if let Some(properties) = opt_object(schema, "properties")? {
            for (key, property) in properties {
                params.push(param_from(key, property, &required)?);
            }
        }
    }
    Ok(PolicyRegistryEntry {
        handler: req_str(object, "handler")?,
        name: req_str(object, "name")?,
        description: opt_str(object, "description")?.unwrap_or_default(),
        is_factory: opt_str(object, "kind")?.as_deref() == Some("factory"),
        params,
    })
}

/// The form's `values` as `factory_params`, by each parameter's kind.
/// # Errors
/// The first value that is not of its kind, as a sentence for the form.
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
    /// # Errors
    /// The read errors; [`SessionError::MalformedResponse`].
    pub async fn policy_registry(&self) -> Result<Vec<PolicyRegistryEntry>, SessionError> {
        self.get_list("/v1/policy-registry", &[], "data", entry_from)
            .await
    }

    /// Adds `entry` as a server-wide default policy named `name` (`POST /v1/policies`), with the form's parameter `values` coerced by [`coerce_policy_params`].
    /// # Errors
    /// `Rejected` (400) before any request for an empty name or a value of the wrong kind; the write errors; `DeliveryUncertain` for an unreadable acknowledgement.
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
        let mut body = Map::new();
        body.insert("name".into(), json!(name));
        body.insert("type".into(), json!("python"));
        body.insert("handler".into(), json!(entry.handler));
        if entry.is_factory {
            let params = coerce_policy_params(&entry.params, values).map_err(bad_request)?;
            body.insert("factory_params".into(), Value::Object(params));
        }
        self.write_acked(
            "POST",
            "/v1/policies",
            &Value::Object(body),
            super::server_admin::policy_from,
        )
        .await
    }

    /// Mints a single-use invite link for a new password account (`POST /auth/invite`, admins on accounts servers), on the connected server's address as the web rebases it.
    /// # Errors
    /// `NotConnected`; `Forbidden` for a non-admin; the write errors; `DeliveryUncertain` when the acknowledgement has no token.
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
        pub url: String => "The register link to send, on the connected server's address.",
        pub expires_at: Option<i64> => "Expiry, Unix seconds.",
        pub is_admin: bool => "The account it creates is an administrator.",
    }
}

/// Decodes an invite reply, building the register link on `base_url`.
/// # Errors
/// A description of the first field with the wrong shape.
pub fn invite_from(value: &Value, base_url: &str) -> Result<MemberInvite, String> {
    let object = as_object(value, "invite")?;
    let token = req_str(object, "token")?;
    if token.is_empty() {
        return Err("`token` is empty".to_owned());
    }
    let encoded: String = url::form_urlencoded::byte_serialize(token.as_bytes()).collect();
    Ok(MemberInvite {
        url: format!(
            "{}/register?invite={encoded}",
            base_url.trim_end_matches('/')
        ),
        expires_at: object.get("expires_at").and_then(Value::as_i64),
        is_admin: object
            .get("is_admin")
            .and_then(Value::as_bool)
            .unwrap_or(false),
    })
}

#[cfg(test)]
#[path = "policy_registry_tests.rs"]
mod tests;
