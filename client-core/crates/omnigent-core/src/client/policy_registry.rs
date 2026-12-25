//! Default policies from the policy registry, and member invites.

use std::collections::BTreeMap;

use serde_json::{Map, Value, json};

use super::SessionError;
use super::json::Obj;
use super::requests::bad_request;
use super::server_admin::DefaultPolicy;

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PolicyParamKind {
        Text, Integer, Number, Boolean, Choice, List, MultiChoice, Object,
    }
}
client_records! {
    uniffi pub struct PolicyParam {
        key: String, kind: PolicyParamKind, description: Option<String>,
        default_value: String, options: Vec<String>, required: bool,
    }
    pub struct PolicyRegistryEntry {
        handler: String, name: String, description: String, is_factory: bool, params: Vec<PolicyParam>,
    }
    uniffi pub struct MemberInvite { url: String, expires_at: Option<i64>, is_admin: bool }
}
fns! {
    #[must_use] pub fn suggested_policy_name(entry: &PolicyRegistryEntry) -> String =>
        entry.name.to_lowercase().split_whitespace().collect::<Vec<_>>().join("_");
    fn default_text(value: Option<&Value>) -> String => match value {
        None | Some(Value::Null) => String::new(),
        Some(Value::String(t)) => t.clone(),
        Some(Value::Array(items)) => items.iter().map(|i| i.as_str().map_or_else(|| i.to_string(), str::to_owned)).collect::<Vec<_>>().join(", "),
        Some(other) => other.to_string(),
    };
    fn string_options(value: Option<&Value>) -> Vec<String> =>
        value.and_then(Value::as_array).map(|items| items.iter().filter_map(Value::as_str).map(str::to_owned).collect()).unwrap_or_default();
    fn param_from(key: &str, schema: &Value, required: &[String]) -> Result<PolicyParam, String> => {
        let obj = Obj::of(schema, key)?;
        let (choices, item_choices) = (string_options(obj.get("enum")), obj.obj("items")?.map(|i| string_options(i.get("enum"))).unwrap_or_default());
        let (kind, options) = match obj.str("type")?.as_deref() {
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
            key = key.to_owned(), = kind, description: str, default_value = default_text(obj.get("default")),
            = options, required = required.iter().any(|n| n == key),
        }}
    };
    fn entry_from(value: &Value) -> Result<PolicyRegistryEntry, String> => {
        let obj = Obj::of(value, "policy registry entry")?;
        let mut params = Vec::new();
        if let Some(schema) = obj.obj("params_schema")? {
            let required = string_options(schema.get("required"));
            if let Some(properties) = schema.obj("properties")? {
                for (key, prop) in properties.0 { params.push(param_from(key, prop, &required)?); }
            }
        }
        decode_obj! { obj => PolicyRegistryEntry {
            handler: req_str, name: req_str, description: str_or,
            is_factory = obj.str("kind")?.as_deref() == Some("factory"), = params,
        }}
    };
    pub fn coerce_policy_params(params: &[PolicyParam], values: &BTreeMap<String, String>) -> Result<Map<String, Value>, String> => {
        let mut coerced = Map::new();
        for param in params {
            let Some(raw) = values.get(&param.key).map(|r| r.trim()).filter(|r| !r.is_empty()) else { continue; };
            let key = &param.key;
            let value = match param.kind {
                PolicyParamKind::Integer => raw.parse::<i64>().map(Value::from).map_err(|_| format!("{key} must be an integer, e.g. 20"))?,
                PolicyParamKind::Number => raw.parse::<f64>().ok().filter(|n| n.is_finite()).map(Value::from).ok_or_else(|| format!("{key} must be a number, e.g. 0.5"))?,
                PolicyParamKind::Boolean => Value::Bool(raw == "true"),
                PolicyParamKind::List | PolicyParamKind::MultiChoice => Value::Array(
                    raw.split(',').map(str::trim).filter(|i| !i.is_empty()).map(|i| Value::String(i.to_owned())).collect()
                ),
                PolicyParamKind::Object => match serde_json::from_str::<Value>(raw) {
                    Ok(object @ Value::Object(_)) => object,
                    Ok(_) => return Err(format!(r#"{key} must be a JSON object, e.g. {{"web_search": 10}}"#)),
                    Err(_) => return Err(format!(r#"{key} must be valid JSON, e.g. {{"web_search": 10}}"#)),
                },
                PolicyParamKind::Text | PolicyParamKind::Choice => Value::String(raw.to_owned()),
            };
            coerced.insert(key.clone(), value);
        }
        Ok(coerced)
    };
    pub fn invite_from(value: &Value, base_url: &str) -> Result<MemberInvite, String> => {
        let obj = Obj::of(value, "invite")?;
        let token = obj.req_str("token")?;
        if token.is_empty() { return Err("`token` is empty".to_owned()); }
        let encoded: String = url::form_urlencoded::byte_serialize(token.as_bytes()).collect();
        Ok(MemberInvite {
            url: format!("{}/register?invite={encoded}", base_url.trim_end_matches('/')),
            expires_at: obj.get("expires_at").and_then(Value::as_i64),
            is_admin: obj.get("is_admin").and_then(Value::as_bool).unwrap_or(false),
        })
    };
}
client_methods! {
    pub get_list policy_registry(&self) -> PolicyRegistryEntry => ("/v1/policy-registry", &[], "data", entry_from);
    pub async fn add_default_policy(&self, entry: &PolicyRegistryEntry, name: &str, values: &BTreeMap<String, String>) -> DefaultPolicy => {
        let name = name.trim();
        if name.is_empty() { return Err(bad_request("Name the policy.")); }
        let factory_params = entry.is_factory.then(|| coerce_policy_params(&entry.params, values).map_err(bad_request)).transpose()?.map(Value::Object);
        let body = json_map!("name" => name, "type" => "python", "handler" => entry.handler; "factory_params" => factory_params);
        self.write_acked("POST", "/v1/policies", &body, super::server_admin::policy_from).await
    };
    pub async fn invite_member(&self, is_admin: bool) -> MemberInvite => {
        let base = self.connected_server().ok_or(SessionError::NotConnected)?.base_url;
        self.write_acked("POST", "/auth/invite", &json!({"is_admin": is_admin}), |r| invite_from(r, &base)).await
    };
}

#[cfg(test)]
#[path = "policy_registry_tests.rs"]
mod tests;
