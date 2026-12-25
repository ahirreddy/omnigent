//! Saved settings and organization-managed preferences backed by host storage.

use std::fmt;
use std::sync::{Arc, Mutex};

use omnigent_core::config::managed as managed_core;
use omnigent_core::config::settings as settings_core;
use serde_json::Value;

use crate::engine::lock;
use crate::errors::{CoreError, core_error};
use crate::host::{ManagedPreferenceSource, SettingsStorage};
use crate::macros::{debug_name, export_impl, ffi_records, map_vec, struct_from};

pub(crate) struct ForeignSettings(pub(crate) Arc<dyn SettingsStorage>);

debug_name!(ForeignSettings, SettingsStore);

impl settings_core::SettingsStorage for ForeignSettings {
    fn get(&self, key: &str) -> Result<Option<Value>, settings_core::SettingsStorageError> {
        let text =
            self.0
                .get(key.to_owned())
                .map_err(|error| settings_core::SettingsStorageError {
                    message: error.to_string(),
                })?;
        text.map(|text| {
            serde_json::from_str(&text).map_err(|error| settings_core::SettingsStorageError {
                message: format!("the stored value is not JSON: {error}"),
            })
        })
        .transpose()
    }

    fn set(
        &self,
        key: &str,
        value: Option<Value>,
    ) -> Result<(), settings_core::SettingsStorageError> {
        self.0
            .set(key.to_owned(), value.map(|value| value.to_string()))
            .map_err(|error| settings_core::SettingsStorageError {
                message: error.to_string(),
            })
    }
}

ffi_records! {
    /// An Electron setting that was not imported.
    [Clone, PartialEq, Eq]
    pub struct SkippedSetting { key: String, value: String, reason: String }
    /// What an Electron settings import did.
    [Clone, PartialEq, Eq]
    pub struct ElectronImportReport {
        imported_server_url: bool, imported_recent_servers: u64, skipped: Vec<SkippedSetting>,
    }
    /// An organization server.
    [Clone, PartialEq, Eq]
    pub struct ManagedServer {
        url: String, name: Option<String>, origin: String, authority: String, display_name: String,
    }
    /// Effective organization server URLs and their source domain.
    [Clone, PartialEq, Eq]
    pub struct ManagedServers {
        servers_domain: Option<String>, servers_are_forced: bool, servers: Vec<ManagedServer>,
    }
}

/// The user's saved server, recent servers and protocol grants.
#[derive(uniffi::Object)]
pub struct SettingsStore {
    inner: Mutex<settings_core::SettingsStore<ForeignSettings>>,
}

export_impl!(SettingsStore {
    /// Loads settings from `storage`.
    new fn load(storage: Arc<dyn SettingsStorage>) -> Result<Arc<Self>, CoreError> => {
        let inner = settings_core::SettingsStore::load(ForeignSettings(storage)).map_err(core_error)?;
        Ok(Arc::new(Self { inner: Mutex::new(inner) }))
    };
    /// The saved server, if any.
    fn server_url() -> Option<String> => |this| lock(&this.inner).server_url().map(str::to_owned);
    /// Recent servers, newest first.
    fn recent_servers() -> Vec<String> => |this| lock(&this.inner).recent_servers().to_vec();
    /// Saves or clears the server URL.
    fn set_server_url(url: Option<String>) -> Result<(), CoreError> => |this|
        lock(&this.inner).set_server_url(url).map_err(core_error);
    /// Puts `url` at the head of recent servers.
    fn remember_recent_server(url: String) -> Result<(), CoreError> => |this|
        lock(&this.inner).remember_recent_server(&url).map_err(core_error);
    /// The server to open at launch when auto-open is enabled.
    fn auto_open_server_url() -> Result<Option<String>, CoreError> => |this|
        lock(&this.inner).auto_open_server_url().map(|u| u.map(str::to_owned)).map_err(core_error);
    /// Records a successful connection to the saved server.
    fn connection_succeeded() -> Result<(), CoreError> => |this|
        lock(&this.inner).connection_succeeded().map_err(core_error);
    /// Stops auto-opening `server_url` after a failed OIDC sign-in.
    fn stop_auto_opening_oidc_server(server_url: String) -> Result<bool, CoreError> => |this|
        lock(&this.inner).stop_auto_opening_oidc_server(&server_url).map_err(core_error);
    /// Suppresses auto-opening `server_url` until the next successful connection.
    fn suppress_auto_opening_oidc_server(server_url: String) -> Result<bool, CoreError> => |this|
        lock(&this.inner).suppress_auto_opening_oidc_server(&server_url).map_err(core_error);
    /// The saved or recent server URL with `origin`.
    fn known_server_url(origin: String) -> Option<String> => |this|
        lock(&this.inner).known_server_url(&origin).map(str::to_owned);
    /// The origins of saved and recent servers.
    fn known_origins() -> Vec<String> => |this| lock(&this.inner).known_origins();
    /// Whether external links with `scheme` may open from `origin`.
    fn is_protocol_allowed(scheme: String, origin: String) -> Result<bool, CoreError> => |this|
        lock(&this.inner).is_protocol_allowed(&scheme, &origin).map_err(core_error);
    /// Allows external links with `scheme` from `origin`.
    fn allow_protocol(scheme: String, origin: String) -> Result<(), CoreError> => |this|
        lock(&this.inner).allow_protocol(&scheme, &origin).map_err(core_error);
    /// Imports Electron settings from JSON object text.
    fn import_electron_settings(json: String) -> Result<ElectronImportReport, CoreError> => |this| {
        let value: Value = serde_json::from_str(&json).map_err(|error| CoreError::Decode {
            message: format!("Electron settings are not JSON: {error}"),
        })?;
        let report = lock(&this.inner).import_electron_settings(&value).map_err(core_error)?;
        Ok(ElectronImportReport {
            imported_server_url: report.imported_server_url,
            imported_recent_servers: u64::try_from(report.imported_recent_servers).unwrap_or(u64::MAX),
            skipped: report.skipped.into_iter().map(|skipped| SkippedSetting {
                key: skipped.key,
                value: skipped.value,
                reason: format!("{:?}", skipped.reason),
            }).collect(),
        })
    };
});

struct_from!(managed_core::ManagedServer => ManagedServer {
    same: [url, name, origin, authority],
    pre(server): { display_name: server.display_name().to_owned() },
});

struct ForeignManaged {
    source: Arc<dyn ManagedPreferenceSource>,
    decode_errors: Arc<Mutex<Vec<String>>>,
}

impl managed_core::ManagedPreferenceSource for ForeignManaged {
    fn value(&self, key: &str, domain: &str) -> Option<Value> {
        let text = self.source.value(key.to_owned(), domain.to_owned())?;
        match serde_json::from_str(&text) {
            Ok(value) => Some(value),
            Err(error) => {
                lock(&self.decode_errors).push(format!(
                    "managed preference {key:?} in {domain} is not JSON: {error}"
                ));
                None
            }
        }
    }

    fn is_forced(&self, key: &str, domain: &str) -> bool {
        self.source.is_forced(key.to_owned(), domain.to_owned())
    }
}

/// Organization-managed preferences across preference domains.
#[derive(uniffi::Object)]
pub struct ManagedPreferences {
    inner: managed_core::ManagedPreferences<ForeignManaged>,
    decode_errors: Arc<Mutex<Vec<String>>>,
}

impl fmt::Debug for ManagedPreferences {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ManagedPreferences")
            .field("domains", &self.inner.domains())
            .finish_non_exhaustive()
    }
}

impl ManagedPreferences {
    fn checked<T>(
        &self,
        result: Result<T, managed_core::ManagedConfigError>,
    ) -> Result<T, CoreError> {
        let errors = std::mem::take(&mut *lock(&self.decode_errors));
        if !errors.is_empty() {
            return Err(CoreError::Decode {
                message: errors.join("; "),
            });
        }
        result.map_err(core_error)
    }
}

export_impl!(ManagedPreferences {
    /// Reads `domains` in priority order.
    new fn new(domains: Vec<String>, source: Arc<dyn ManagedPreferenceSource>) -> Arc<Self> => {
        let decode_errors = Arc::new(Mutex::new(Vec::new()));
        Arc::new(Self {
            inner: managed_core::ManagedPreferences::new(
                domains,
                ForeignManaged { source, decode_errors: Arc::clone(&decode_errors) },
            ),
            decode_errors,
        })
    };
    /// Reads the macOS desktop domains for `bundle_identifier`.
    new fn desktop(bundle_identifier: Option<String>, source: Arc<dyn ManagedPreferenceSource>) -> Arc<Self> =>
        Self::new(managed_core::desktop_domains(bundle_identifier.as_deref()), source);
    /// The domains read in order.
    fn domains() -> Vec<String> => |this| this.inner.domains().to_vec();
    /// The organization servers.
    fn servers() -> Result<ManagedServers, CoreError> => |this| {
        let snapshot = this.checked(this.inner.servers())?;
        Ok(ManagedServers {
            servers_domain: snapshot.servers_domain,
            servers_are_forced: snapshot.servers_are_forced,
            servers: map_vec(snapshot.servers),
        })
    };
    /// Whether internal features are enabled.
    fn internal_features_enabled() -> Result<bool, CoreError> => |this|
        this.checked(this.inner.internal_features_enabled());
});
