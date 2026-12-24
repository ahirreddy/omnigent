//! Saved settings and organization-managed preferences backed by host storage.

use std::fmt;
use std::sync::{Arc, Mutex};

use omnigent_core::config::managed as managed_core;
use omnigent_core::config::settings as settings_core;
use serde_json::Value;

use crate::engine::lock;
use crate::errors::{CoreError, core_error};
use crate::host::{ManagedPreferenceSource, SettingsStorage};
use crate::macros::{debug_name, ffi_records, map_vec};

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

#[uniffi::export]
impl SettingsStore {
    /// Loads settings from `storage`.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Settings`] when storage fails or holds an unexpected value.
    #[uniffi::constructor]
    pub fn load(storage: Arc<dyn SettingsStorage>) -> Result<Arc<Self>, CoreError> {
        let inner =
            settings_core::SettingsStore::load(ForeignSettings(storage)).map_err(core_error)?;
        Ok(Arc::new(Self {
            inner: Mutex::new(inner),
        }))
    }

    /// The saved server, if any.
    pub fn server_url(&self) -> Option<String> {
        lock(&self.inner).server_url().map(str::to_owned)
    }

    /// Recent servers, newest first.
    pub fn recent_servers(&self) -> Vec<String> {
        lock(&self.inner).recent_servers().to_vec()
    }

    /// Saves or clears the server URL.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Settings`].
    pub fn set_server_url(&self, url: Option<String>) -> Result<(), CoreError> {
        lock(&self.inner).set_server_url(url).map_err(core_error)
    }

    /// Puts `url` at the head of recent servers.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Settings`].
    pub fn remember_recent_server(&self, url: String) -> Result<(), CoreError> {
        lock(&self.inner)
            .remember_recent_server(&url)
            .map_err(core_error)
    }

    /// The server to open at launch when auto-open is enabled.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Settings`].
    pub fn auto_open_server_url(&self) -> Result<Option<String>, CoreError> {
        lock(&self.inner)
            .auto_open_server_url()
            .map(|url| url.map(str::to_owned))
            .map_err(core_error)
    }

    /// Records a successful connection to the saved server.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Settings`].
    pub fn connection_succeeded(&self) -> Result<(), CoreError> {
        lock(&self.inner).connection_succeeded().map_err(core_error)
    }

    /// Stops auto-opening `server_url` after a failed OIDC sign-in.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Settings`].
    pub fn stop_auto_opening_oidc_server(&self, server_url: String) -> Result<bool, CoreError> {
        lock(&self.inner)
            .stop_auto_opening_oidc_server(&server_url)
            .map_err(core_error)
    }

    /// Suppresses auto-opening `server_url` until the next successful connection.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Settings`].
    pub fn suppress_auto_opening_oidc_server(&self, server_url: String) -> Result<bool, CoreError> {
        lock(&self.inner)
            .suppress_auto_opening_oidc_server(&server_url)
            .map_err(core_error)
    }

    /// The saved or recent server URL with `origin`.
    pub fn known_server_url(&self, origin: String) -> Option<String> {
        lock(&self.inner)
            .known_server_url(&origin)
            .map(str::to_owned)
    }

    /// The origins of saved and recent servers.
    pub fn known_origins(&self) -> Vec<String> {
        lock(&self.inner).known_origins()
    }

    /// Whether external links with `scheme` may open from `origin`.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Settings`].
    pub fn is_protocol_allowed(&self, scheme: String, origin: String) -> Result<bool, CoreError> {
        lock(&self.inner)
            .is_protocol_allowed(&scheme, &origin)
            .map_err(core_error)
    }

    /// Allows external links with `scheme` from `origin`.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Settings`].
    pub fn allow_protocol(&self, scheme: String, origin: String) -> Result<(), CoreError> {
        lock(&self.inner)
            .allow_protocol(&scheme, &origin)
            .map_err(core_error)
    }

    /// Imports Electron settings from JSON object text.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Decode`] or [`CoreError::Settings`].
    pub fn import_electron_settings(
        &self,
        json: String,
    ) -> Result<ElectronImportReport, CoreError> {
        let value: Value = serde_json::from_str(&json).map_err(|error| CoreError::Decode {
            message: format!("Electron settings are not JSON: {error}"),
        })?;
        let report = lock(&self.inner)
            .import_electron_settings(&value)
            .map_err(core_error)?;
        Ok(ElectronImportReport {
            imported_server_url: report.imported_server_url,
            imported_recent_servers: u64::try_from(report.imported_recent_servers)
                .unwrap_or(u64::MAX),
            skipped: report
                .skipped
                .into_iter()
                .map(|skipped| SkippedSetting {
                    key: skipped.key,
                    value: skipped.value,
                    reason: format!("{:?}", skipped.reason),
                })
                .collect(),
        })
    }
}

impl From<managed_core::ManagedServer> for ManagedServer {
    fn from(server: managed_core::ManagedServer) -> Self {
        Self {
            display_name: server.display_name().to_owned(),
            url: server.url,
            name: server.name,
            origin: server.origin,
            authority: server.authority,
        }
    }
}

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

#[uniffi::export]
impl ManagedPreferences {
    /// Reads `domains` in priority order.
    #[uniffi::constructor]
    pub fn new(domains: Vec<String>, source: Arc<dyn ManagedPreferenceSource>) -> Arc<Self> {
        let decode_errors = Arc::new(Mutex::new(Vec::new()));
        Arc::new(Self {
            inner: managed_core::ManagedPreferences::new(
                domains,
                ForeignManaged {
                    source,
                    decode_errors: Arc::clone(&decode_errors),
                },
            ),
            decode_errors,
        })
    }

    /// Reads the macOS desktop domains for `bundle_identifier`.
    #[uniffi::constructor]
    pub fn desktop(
        bundle_identifier: Option<String>,
        source: Arc<dyn ManagedPreferenceSource>,
    ) -> Arc<Self> {
        Self::new(
            managed_core::desktop_domains(bundle_identifier.as_deref()),
            source,
        )
    }

    /// The domains read in order.
    pub fn domains(&self) -> Vec<String> {
        self.inner.domains().to_vec()
    }

    /// The organization servers.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::ManagedConfig`] or [`CoreError::Decode`].
    pub fn servers(&self) -> Result<ManagedServers, CoreError> {
        let snapshot = self.checked(self.inner.servers())?;
        Ok(ManagedServers {
            servers_domain: snapshot.servers_domain,
            servers_are_forced: snapshot.servers_are_forced,
            servers: map_vec(snapshot.servers),
        })
    }

    /// Whether internal features are enabled.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::ManagedConfig`] or [`CoreError::Decode`].
    pub fn internal_features_enabled(&self) -> Result<bool, CoreError> {
        self.checked(self.inner.internal_features_enabled())
    }
}
