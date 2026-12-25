//! Host-method parameter validation and result shaping for extensions.

use serde_json::{Map, Value, json};

use super::{ExtensionHostError, ExtensionPage, bounded};
use crate::macros::{build, choose, fmt, lut, methods, pub_consts, pub_structs};

pub_consts! {
    const MAX_ID_CHARS: usize = 256;
    const MAX_PROJECT_NAME_CHARS: usize = 100;
    const MAX_PROJECT_ICON_CHARS: usize = 16;
    const MAX_PULL_REQUEST_TITLE_CHARS: usize = 256;
    const MAX_STORAGE_KEY_CHARS: usize = 128;
    const MAX_STORAGE_VALUE_BYTES: usize = 32 * 1024;
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "ExtensionStorageWrite"))] pub struct StorageWrite { pub key: String, pub json: String, pub size: u64 }
}

methods! {
    fn object(params: Option<&Value>) -> Result<&Map<String, Value>, ExtensionHostError> {
        params.and_then(Value::as_object).ok_or_else(|| ExtensionHostError::invalid_params("Expected an object"))
    }
    fn id_param(params: Option<&Value>, key: &str, problem: &str) -> Result<String, ExtensionHostError> {
        lut! { object(params)?.get(key);
            Some(Value::String(id)) if !id.is_empty() && id.chars().count() <= MAX_ID_CHARS => Ok(id.clone());
            _ => Err(ExtensionHostError::invalid_params(problem));
        }
    }
    /// `navigation.openPage`: route of extension's page `pageId`.
    /// # Errors
    /// `InvalidParams` or `PermissionDenied`.
    pub fn page_route_param(params: Option<&Value>, pages: &[ExtensionPage]) -> Result<String, ExtensionHostError> {
        let input = object(params)?;
        let Some(Value::String(page_id)) = input.get("pageId") else { return Err(ExtensionHostError::invalid_params("pageId is required")); };
        let page = pages.iter().find(|p| &p.id == page_id).ok_or_else(|| ExtensionHostError::new("PermissionDenied", "Page is not owned by extension"))?;
        lut! { input.get("params");
            None => {};
            Some(Value::Object(values)) => for (k, v) in values {
                if !matches!(v, Value::String(_) | Value::Number(_) | Value::Bool(_)) {
                    return Err(ExtensionHostError::invalid_params(fmt! { "Page parameter {k} is invalid" }));
                }
            };
            Some(_) => return Err(ExtensionHostError::invalid_params("Expected an object"));
        }
        Ok(page.route.clone())
    }
    /// `navigation.openSession` and `sessions.pullRequest`: session id.
    /// # Errors
    /// `InvalidParams`.
    pub fn session_id_param(params: Option<&Value>) -> Result<String, ExtensionHostError> { id_param(params, "sessionId", "sessionId is invalid") }
    /// `navigation.openNewSession`: optional project id.
    /// # Errors
    /// `InvalidParams`.
    pub fn new_session_project_param(params: Option<&Value>) -> Result<Option<String>, ExtensionHostError> {
        if params.is_none() { return Ok(None); }
        lut! { object(params)?.get("projectId"); None | Some(Value::Null) => Ok(None); Some(_) => id_param(params, "projectId", "projectId is invalid").map(Some); }
    }
    /// `navigation.openExternal`: the URL.
    /// # Errors
    /// `PermissionDenied` for non-string URLs.
    pub fn external_url_param(params: Option<&Value>) -> Result<String, ExtensionHostError> {
        lut! { object(params)?.get("url"); Some(Value::String(u)) => Ok(u.clone()); _ => Err(ExtensionHostError::new("PermissionDenied", "URL was not provided by the host")); }
    }
    /// `projects.create`: trimmed project name.
    /// # Errors
    /// `InvalidParams`.
    pub fn project_name_param(params: Option<&Value>) -> Result<String, ExtensionHostError> {
        let Some(Value::String(name)) = object(params)?.get("name") else { return Err(ExtensionHostError::invalid_params("name is required")); };
        let trimmed = name.trim();
        if !(1..=MAX_PROJECT_NAME_CHARS).contains(&trimmed.chars().count()) {
            return Err(ExtensionHostError::invalid_params(fmt! { "name must be 1 to {MAX_PROJECT_NAME_CHARS} characters" }));
        }
        Ok(trimmed.to_owned())
    }
    /// `storage.user.get` / `delete`: validated storage key.
    /// # Errors
    /// `InvalidParams` or `InvalidKey`.
    pub fn storage_key_param(params: Option<&Value>) -> Result<String, ExtensionHostError> {
        let input = object(params)?;
        let invalid = || ExtensionHostError::new("InvalidKey", "Storage key is invalid");
        let Some(Value::String(key)) = input.get("key") else { return Err(invalid()); };
        let mut chars = key.chars();
        let ok = chars.next().is_some_and(|c| c.is_ascii_alphanumeric())
            && chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
            && key.chars().count() <= MAX_STORAGE_KEY_CHARS;
        choose! { ok => Ok(key.clone()); Err(invalid()) }
    }
    /// `storage.user.set`: key and serialized JSON value.
    /// # Errors
    /// `InvalidParams`, `InvalidKey`, `InvalidValue`, or `QuotaExceeded`.
    pub fn storage_write_param(params: Option<&Value>) -> Result<StorageWrite, ExtensionHostError> {
        let key = storage_key_param(params)?;
        let value = object(params)?.get("value").ok_or_else(|| ExtensionHostError::new("InvalidValue", "Storage value must be JSON serializable"))?;
        let json = value.to_string();
        if json.len() > MAX_STORAGE_VALUE_BYTES { return Err(ExtensionHostError::new("QuotaExceeded", "Storage value exceeds 32 KB")); }
        Ok(build! { StorageWrite { size: u64::try_from(json.len()).unwrap_or(u64::MAX), key, json } })
    }
    /// A project as an extension sees it.
    /// # Errors
    /// `HostError` for a missing or invalid id.
    pub fn project_result(id: Option<&str>, name: &str, icon: Option<&str>) -> Result<Value, ExtensionHostError> {
        let id = id.filter(|i| !i.is_empty() && i.chars().count() <= MAX_ID_CHARS).ok_or_else(|| ExtensionHostError::host("Project id is malformed"))?;
        let icon = icon.filter(|i| !i.is_empty()).map(|i| bounded(i, MAX_PROJECT_ICON_CHARS));
        Ok(json!({"id": id, "name": bounded(name, MAX_PROJECT_NAME_CHARS), "icon": icon}))
    }
    #[must_use] pub fn cached_projects_result(projects: &[(Option<String>, String, Option<String>)]) -> Value => "`projects.list`: first-class projects." {
        Value::Array(projects.iter().filter_map(|(id, n, i)| project_result(id.as_deref(), n, i.as_deref()).ok()).collect())
    }
    #[must_use] pub fn pull_request_result(number: u64, title: &str, state: &str, url: &str) -> Value => "`sessions.pullRequest`, or `null` unless `https`." {
        choose! { url.starts_with("https://") => json!({"number": number, "title": bounded(title, MAX_PULL_REQUEST_TITLE_CHARS), "state": state, "url": url}); Value::Null }
    }
    #[must_use] pub fn theme_result(dark: bool) -> Value => "`theme.getCurrent` / `theme.changed` payload." {
        json!({"theme": choose! { dark => "dark"; "light" }})
    }
}
