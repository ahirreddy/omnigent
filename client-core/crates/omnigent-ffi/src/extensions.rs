//! Server extensions: the catalog, bundle assets and session pages an extension page reads, and
//! the host side of its bridge (documents, messages, permissions and method parameters).

pub use omnigent_core::extension_reads::ExtensionAsset;
use omnigent_core::extensions as core;
pub use omnigent_core::extensions::{
    Extension, ExtensionBundle, ExtensionIdentity, ExtensionNavigation, ExtensionNavigationEntry,
    ExtensionPage, ExtensionSessionRow, SessionPageRequest as ExtensionSessionPageRequest,
    SessionRows as ExtensionSessionRows, StorageWrite as ExtensionStorageWrite,
};
use serde_json::Value;

use crate::client::ClientCore;
use crate::errors::CoreError;

/// A message from an extension's page.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum ExtensionInbound {
    /// The page activated.
    Ready,
    /// The page's SDK speaks another bridge version.
    Incompatible {
        /// The SDK's version.
        sdk_api_version: f64,
    },
    /// The page failed to activate.
    Failed {
        /// Why.
        message: String,
    },
    /// A host method call.
    Request {
        /// The request's id.
        request_id: String,
        /// The method.
        method: String,
        /// Its parameters as JSON, when it sent any.
        params_json: Option<String>,
    },
    /// The page gave up on a request.
    Cancel {
        /// The request's id.
        request_id: String,
    },
}

/// Why a host method failed, as the extension is told.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum ExtensionHostFault {
    /// The method failed with one of the SDK's codes.
    #[error("{code}: {message}")]
    Failed {
        /// The code (`InvalidParams`, `PermissionDenied`, `HostError`...).
        code: String,
        /// What went wrong.
        message: String,
    },
}

impl From<core::ExtensionHostError> for ExtensionHostFault {
    fn from(error: core::ExtensionHostError) -> Self {
        Self::Failed {
            code: error.code,
            message: error.message,
        }
    }
}

/// A project as the app lists it.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ExtensionProjectRow {
    /// The first-class id; `None` for a label-only project.
    pub id: Option<String>,
    /// Name.
    pub name: String,
    /// Icon.
    pub icon: Option<String>,
}

/// `params_json` parsed; text that is not JSON is the same as no parameters, which every method
/// refuses as it refuses a missing object.
fn parsed(params_json: Option<&str>) -> Option<Value> {
    params_json.and_then(|text| serde_json::from_str(text).ok())
}

fn result_value(result_json: &str) -> Result<Value, ExtensionHostFault> {
    serde_json::from_str(result_json).map_err(|_| ExtensionHostFault::Failed {
        code: "HostError".to_owned(),
        message: "Host call failed".to_owned(),
    })
}

#[uniffi::export]
impl ClientCore {
    /// The enabled extensions; a server without extensions has none.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors and `MalformedResponse`.
    pub async fn extensions(&self) -> Result<Vec<Extension>, CoreError> {
        self.sessions().extensions().await.map_err(CoreError::from)
    }

    /// Reads one of extension `extension_id`'s bundle assets.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidInput` for a URL that is not one of its assets, the read
    /// errors and `MalformedResponse`.
    pub async fn extension_asset(
        &self,
        extension_id: String,
        url: String,
    ) -> Result<ExtensionAsset, CoreError> {
        self.sessions()
            .extension_asset(&extension_id, &url)
            .await
            .map_err(CoreError::from)
    }

    /// A page of the caller's top-level, unarchived sessions for `sessions.listPage`.
    ///
    /// # Errors
    ///
    /// [`ExtensionHostFault`]: what the extension is told.
    pub async fn extension_session_rows(
        &self,
        request: ExtensionSessionPageRequest,
    ) -> Result<ExtensionSessionRows, ExtensionHostFault> {
        self.sessions()
            .extension_session_rows(&request)
            .await
            .map_err(ExtensionHostFault::from)
    }
}

/// Every extension's sidebar entries, by order then id, each with its page.
#[uniffi::export]
pub fn extension_navigation_entries(extensions: Vec<Extension>) -> Vec<ExtensionNavigationEntry> {
    core::navigation_entries(&extensions)
}

/// The bundle's sandboxed document for one mount.
#[uniffi::export]
pub fn extension_document(script: String, styles: String, identity: ExtensionIdentity) -> String {
    core::build_extension_document(&script, &styles, &identity)
}

/// The native page framing `document`, with the relay to the app.
#[uniffi::export]
pub fn extension_host_page(document: String, title: String, nonce: String) -> String {
    core::build_host_page(&document, &title, &nonce)
}

/// The message in `text` when it is a well-formed message for `identity`.
#[uniffi::export]
pub fn extension_inbound(text: String, identity: ExtensionIdentity) -> Option<ExtensionInbound> {
    let message = core::parse_inbound(&text, &identity)?;
    Some(match message {
        core::ExtensionInbound::Ready => ExtensionInbound::Ready,
        core::ExtensionInbound::Incompatible { sdk_api_version } => {
            ExtensionInbound::Incompatible { sdk_api_version }
        }
        core::ExtensionInbound::Failed { message } => ExtensionInbound::Failed { message },
        core::ExtensionInbound::Request {
            request_id,
            method,
            params,
        } => ExtensionInbound::Request {
            request_id,
            method,
            params_json: params.map(|params| params.to_string()),
        },
        core::ExtensionInbound::Cancel { request_id } => ExtensionInbound::Cancel { request_id },
    })
}

/// The host methods `permissions` grant, sorted.
#[uniffi::export]
pub fn extension_granted_methods(permissions: Vec<String>) -> Vec<String> {
    core::granted_host_methods(&permissions)
}

/// `init` for the mount.
#[uniffi::export]
pub fn extension_init_message(identity: ExtensionIdentity, capabilities: Vec<String>) -> String {
    core::init_message(&identity, &capabilities)
}

/// The answer to a request with `result_json`, or `ResponseTooLarge`.
#[uniffi::export]
pub fn extension_response_message(
    identity: ExtensionIdentity,
    request_id: String,
    method: String,
    result_json: String,
) -> String {
    match result_value(&result_json) {
        Ok(result) => core::response_message(&identity, &request_id, &method, &result),
        Err(ExtensionHostFault::Failed { code, message }) => {
            core::error_response_message(&identity, &request_id, &code, &message)
        }
    }
}

/// A failed answer to a request.
#[uniffi::export]
pub fn extension_error_message(
    identity: ExtensionIdentity,
    request_id: String,
    code: String,
    message: String,
) -> String {
    core::error_response_message(&identity, &request_id, &code, &message)
}

/// An event for subscribers; `None` when it is over the budget or `value_json` is not JSON.
#[uniffi::export]
pub fn extension_event_message(
    identity: ExtensionIdentity,
    event: String,
    value_json: String,
) -> Option<String> {
    let value: Value = serde_json::from_str(&value_json).ok()?;
    core::event_message(&identity, &event, &value)
}

/// `dispose` for the mount.
#[uniffi::export]
pub fn extension_dispose_message(identity: ExtensionIdentity) -> String {
    core::dispose_message(&identity)
}

/// `navigation.openPage`: the route of the page it names among `pages`.
///
/// # Errors
///
/// [`ExtensionHostFault`] for bad parameters or a page the extension does not own.
#[uniffi::export]
pub fn extension_page_route(
    params_json: Option<String>,
    pages: Vec<ExtensionPage>,
) -> Result<String, ExtensionHostFault> {
    Ok(core::page_route_param(
        parsed(params_json.as_deref()).as_ref(),
        &pages,
    )?)
}

/// `navigation.openSession` and `sessions.pullRequest`: the session id.
///
/// # Errors
///
/// [`ExtensionHostFault`] `InvalidParams`.
#[uniffi::export]
pub fn extension_session_id(params_json: Option<String>) -> Result<String, ExtensionHostFault> {
    Ok(core::session_id_param(
        parsed(params_json.as_deref()).as_ref(),
    )?)
}

/// `navigation.openNewSession`: the project to start in, if any.
///
/// # Errors
///
/// [`ExtensionHostFault`] `InvalidParams`.
#[uniffi::export]
pub fn extension_new_session_project(
    params_json: Option<String>,
) -> Result<Option<String>, ExtensionHostFault> {
    Ok(core::new_session_project_param(
        parsed(params_json.as_deref()).as_ref(),
    )?)
}

/// `navigation.openExternal`: the URL, which the host opens only if it handed it out.
///
/// # Errors
///
/// [`ExtensionHostFault`] for parameters without a URL.
#[uniffi::export]
pub fn extension_external_url(params_json: Option<String>) -> Result<String, ExtensionHostFault> {
    Ok(core::external_url_param(
        parsed(params_json.as_deref()).as_ref(),
    )?)
}

/// `projects.create`: the trimmed name.
///
/// # Errors
///
/// [`ExtensionHostFault`] `InvalidParams`.
#[uniffi::export]
pub fn extension_project_name(params_json: Option<String>) -> Result<String, ExtensionHostFault> {
    Ok(core::project_name_param(
        parsed(params_json.as_deref()).as_ref(),
    )?)
}

/// `storage.user.get` and `storage.user.delete`: the key.
///
/// # Errors
///
/// [`ExtensionHostFault`] `InvalidParams` or `InvalidKey`.
#[uniffi::export]
pub fn extension_storage_key(params_json: Option<String>) -> Result<String, ExtensionHostFault> {
    Ok(core::storage_key_param(
        parsed(params_json.as_deref()).as_ref(),
    )?)
}

/// `storage.user.set`: the key and value.
///
/// # Errors
///
/// [`ExtensionHostFault`] `InvalidParams`, `InvalidKey`, `InvalidValue` or `QuotaExceeded`.
#[uniffi::export]
pub fn extension_storage_write(
    params_json: Option<String>,
) -> Result<ExtensionStorageWrite, ExtensionHostFault> {
    Ok(core::storage_write_param(
        parsed(params_json.as_deref()).as_ref(),
    )?)
}

/// `sessions.listPage` and `sessions.getCached`: the page asked for.
///
/// # Errors
///
/// [`ExtensionHostFault`] `InvalidParams`.
#[uniffi::export]
pub fn extension_session_page_request(
    params_json: Option<String>,
) -> Result<ExtensionSessionPageRequest, ExtensionHostFault> {
    Ok(core::session_page_request(
        parsed(params_json.as_deref()).as_ref(),
    )?)
}

/// `sessions.listPage`'s answer as JSON.
///
/// # Errors
///
/// [`ExtensionHostFault`] `HostError` when no session fits or the cursor is missing.
#[uniffi::export]
pub fn extension_session_page_result(
    page: ExtensionSessionRows,
) -> Result<String, ExtensionHostFault> {
    Ok(core::session_page_result(&page)?.to_string())
}

/// `sessions.getCached`'s answer as JSON: the first `limit` rows, or `null`.
#[uniffi::export]
pub fn extension_cached_sessions_result(rows: Vec<ExtensionSessionRow>, limit: u32) -> String {
    core::cached_sessions_result(&rows, limit).to_string()
}

/// `projects.list`'s answer as JSON: the first-class projects.
#[uniffi::export]
pub fn extension_projects_result(projects: Vec<ExtensionProjectRow>) -> String {
    let projects: Vec<(Option<String>, String, Option<String>)> = projects
        .into_iter()
        .map(|project| (project.id, project.name, project.icon))
        .collect();
    core::cached_projects_result(&projects).to_string()
}

/// `projects.create`'s answer as JSON.
///
/// # Errors
///
/// [`ExtensionHostFault`] `HostError` for a project without an id.
#[uniffi::export]
pub fn extension_project_result(
    project: ExtensionProjectRow,
) -> Result<String, ExtensionHostFault> {
    Ok(core::project_result(
        project.id.as_deref(),
        &project.name,
        project.icon.as_deref(),
    )?
    .to_string())
}

/// `sessions.pullRequest`'s answer as JSON; `null` unless the PR page is `https`.
#[uniffi::export]
pub fn extension_pull_request_result(
    number: u64,
    title: String,
    state: String,
    url: String,
) -> String {
    core::pull_request_result(number, &title, &state, &url).to_string()
}

/// `theme.getCurrent`'s answer and the `theme.changed` value as JSON.
#[uniffi::export]
pub fn extension_theme_result(dark: bool) -> String {
    core::theme_result(dark).to_string()
}
