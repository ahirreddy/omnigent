//! The platform-independent half of the shells' settings store.

use std::collections::BTreeMap;

use serde_json::{Map, Value};

use crate::config::origin_identity;
use crate::macros::{pub_enums, pub_structs};

/// The storage keys, shared with the Swift `SettingsStore`.
pub mod keys {
    /// The saved server URL (`String`).
    pub const SERVER_URL: &str = "omnigent.serverURL";
    /// Recent server URLs, most recent first (`[String]`).
    pub const RECENT_SERVERS: &str = "omnigent.recentServers";
    /// Protocol-handler grants, origin to schemes (`[String: [String]]`).
    pub const ALLOWED_PROTOCOLS: &str = "omnigent.allowedProtocols";
    /// The saved server whose last sign-in was refused (`String`).
    pub const AUTO_OPEN_SUPPRESSED_SERVER: &str = "omnigent.autoOpenSuppressedServer";
}

/// How many recent servers are kept.
pub const MAX_RECENT_SERVERS: usize = 5;

/// A host storage failure, with the platform's message.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[error("{message}")]
pub struct SettingsStorageError {
    /// Host-provided detail.
    pub message: String,
}

/// Host key-value persistence (`UserDefaults`, a JSON file, `localStorage`).
pub trait SettingsStorage {
    /// The value stored under `key`, or `None`.
    /// # Errors
    /// [`SettingsStorageError`] when the store cannot be read.
    fn get(&self, key: &str) -> Result<Option<Value>, SettingsStorageError>;

    /// Stores `value` under `key`; `None` removes the key.
    /// # Errors
    /// [`SettingsStorageError`] when the store cannot be written.
    fn set(&self, key: &str, value: Option<Value>) -> Result<(), SettingsStorageError>;
}

pub_enums! {
    /// Why a settings operation failed.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum SettingsError {
        #[error("settings storage failed for {key}: {source}")] Storage {
            key: String => "The key being read or written.",
            #[source] source: SettingsStorageError => "The host's error.",
        } => "The host store failed for `key`.",
        #[error("stored setting {key} is not {expected}")] UnexpectedValue {
            key: String => "The key.",
            expected: &'static str => "What was expected, for example `\"an array of strings\"`.",
        } => "The stored value under `key` has the wrong type.",
        #[error("the settings to import are not a JSON object")] ImportNotAnObject => "The Electron settings to import are not a JSON object.",
    }
}

/// The user's server settings over a host store.
#[derive(Debug)]
pub struct SettingsStore<S> {
    storage: S,
    server_url: Option<String>,
    recent_servers: Vec<String>,
}

impl<S: SettingsStorage> SettingsStore<S> {
    /// Loads the saved server and recents.
    /// # Errors
    /// [`SettingsError`] when storage fails or holds a value of the wrong type.
    pub fn load(storage: S) -> Result<Self, SettingsError> {
        let server_url = read_string(&storage, keys::SERVER_URL)?;
        let recent_servers = read_string_list(&storage, keys::RECENT_SERVERS)?.unwrap_or_default();
        Ok(Self {
            storage,
            server_url,
            recent_servers,
        })
    }

    /// The host store.
    pub const fn storage(&self) -> &S {
        &self.storage
    }

    /// The saved (default) server URL: the Connect prefill and, unless suppressed, the server opened on launch.
    #[must_use]
    pub fn server_url(&self) -> Option<&str> {
        self.server_url.as_deref()
    }

    /// Recent server URLs, most recent first, at most [`MAX_RECENT_SERVERS`].
    #[must_use]
    pub fn recent_servers(&self) -> &[String] {
        &self.recent_servers
    }

    /// Saves (or clears) the server URL.
    /// # Errors
    /// [`SettingsError`] when storage fails; the cached value is unchanged then.
    pub fn set_server_url(&mut self, url: Option<String>) -> Result<(), SettingsError> {
        write(
            &self.storage,
            keys::SERVER_URL,
            url.clone().map(Value::String),
        )?;
        self.server_url = url;
        let suppressed = read_string(&self.storage, keys::AUTO_OPEN_SUPPRESSED_SERVER)?;
        if suppressed.is_some() && suppressed != self.server_url {
            write(&self.storage, keys::AUTO_OPEN_SUPPRESSED_SERVER, None)?;
        }
        Ok(())
    }

    /// Records `url` (the clean server URL, never a `/c/<id>` load URL) at the head of the recents, de-duplicated and capped at [`MAX_RECENT_SERVERS`].
    /// # Errors
    /// [`SettingsError`] when storage fails; the cached list is unchanged then.
    pub fn remember_recent_server(&mut self, url: &str) -> Result<(), SettingsError> {
        let recents = with_recent(url, &self.recent_servers);
        write(
            &self.storage,
            keys::RECENT_SERVERS,
            Some(string_list(&recents)),
        )?;
        self.recent_servers = recents;
        Ok(())
    }

    /// Clears the saved server when `matches` accepts it (for example a Databricks credential scope comparison done by the host).
    /// # Errors
    /// [`SettingsError`] when storage fails.
    pub fn stop_auto_opening_matching(
        &mut self,
        matches: impl FnOnce(&str) -> bool,
    ) -> Result<bool, SettingsError> {
        match self.server_url.as_deref() {
            Some(saved) if matches(saved) => {
                self.set_server_url(None)?;
                Ok(true)
            }
            _ => Ok(false),
        }
    }

    /// After signing out of an OIDC server, stops reopening it on launch.
    /// # Errors
    /// [`SettingsError`] when storage fails.
    pub fn stop_auto_opening_oidc_server(
        &mut self,
        server_url: &str,
    ) -> Result<bool, SettingsError> {
        let target = origin_identity(server_url);
        self.stop_auto_opening_matching(|saved| same_origin(saved, target.as_deref()))
    }

    /// After an OIDC server refuses a sign-in, keeps it as the Connect prefill but stops reopening it on launch.
    /// # Errors
    /// [`SettingsError`] when storage fails.
    pub fn suppress_auto_opening_oidc_server(
        &mut self,
        server_url: &str,
    ) -> Result<bool, SettingsError> {
        let target = origin_identity(server_url);
        let Some(saved) = self
            .server_url
            .as_deref()
            .filter(|saved| same_origin(saved, target.as_deref()))
        else {
            return Ok(false);
        };
        write(
            &self.storage,
            keys::AUTO_OPEN_SUPPRESSED_SERVER,
            Some(Value::String(saved.to_owned())),
        )?;
        Ok(true)
    }

    /// The saved server to open on launch; `None` when there is none or its sign-in was refused.
    /// # Errors
    /// [`SettingsError`] when storage fails.
    pub fn auto_open_server_url(&self) -> Result<Option<&str>, SettingsError> {
        let suppressed = read_string(&self.storage, keys::AUTO_OPEN_SUPPRESSED_SERVER)?;
        Ok(self
            .server_url
            .as_deref()
            .filter(|saved| suppressed.as_deref() != Some(*saved)))
    }

    /// A server loaded: a refusal recorded for it no longer applies.
    /// # Errors
    /// [`SettingsError`] when storage fails.
    pub fn connection_succeeded(&mut self) -> Result<(), SettingsError> {
        write(&self.storage, keys::AUTO_OPEN_SUPPRESSED_SERVER, None)
    }

    /// The recorded URL (origin, or origin plus workspace mount) of a server the user connected to whose origin is `origin`, the saved server first, then recents.
    #[must_use]
    pub fn known_server_url(&self, origin: &str) -> Option<&str> {
        self.candidates()
            .find(|candidate| origin_identity(candidate).as_deref() == Some(origin))
    }

    /// Origins of every server the user connected to (saved server and recents), in that order, without duplicates.
    #[must_use]
    pub fn known_origins(&self) -> Vec<String> {
        let mut origins: Vec<String> = Vec::new();
        for origin in self.candidates().filter_map(origin_identity) {
            if !origins.contains(&origin) {
                origins.push(origin);
            }
        }
        origins
    }

    /// Whether the user allowed `origin` to open `scheme` links (for example `vscode`).
    /// # Errors
    /// [`SettingsError`] when storage fails or holds a value of the wrong type.
    pub fn is_protocol_allowed(&self, scheme: &str, origin: &str) -> Result<bool, SettingsError> {
        let scheme = scheme.to_lowercase();
        Ok(self
            .allowed_protocols()?
            .get(origin)
            .is_some_and(|schemes| schemes.contains(&scheme)))
    }

    /// Allows `origin` to open `scheme` links from now on.
    /// # Errors
    /// [`SettingsError`] when storage fails or holds a value of the wrong type.
    pub fn allow_protocol(&mut self, scheme: &str, origin: &str) -> Result<(), SettingsError> {
        let mut grants = self.allowed_protocols()?;
        let schemes = grants.entry(origin.to_owned()).or_default();
        let scheme = scheme.to_lowercase();
        if !schemes.contains(&scheme) {
            schemes.push(scheme);
        }
        let object: Map<String, Value> = grants
            .into_iter()
            .map(|(origin, schemes)| (origin, string_list(&schemes)))
            .collect();
        write(
            &self.storage,
            keys::ALLOWED_PROTOCOLS,
            Some(Value::Object(object)),
        )
    }

    /// Imports the Electron shell's `settings.json` (`server_url`, `recent_servers`) for a user moving to the native app.
    /// # Errors
    /// [`SettingsError::ImportNotAnObject`], or a storage failure.
    pub fn import_electron_settings(
        &mut self,
        electron: &Value,
    ) -> Result<ElectronImportReport, SettingsError> {
        let Value::Object(settings) = electron else {
            return Err(SettingsError::ImportNotAnObject);
        };
        let mut report = ElectronImportReport::default();

        match settings.get("server_url") {
            None | Some(Value::Null) => {}
            Some(Value::String(url)) if self.server_url.is_none() => {
                self.set_server_url(Some(url.clone()))?;
                report.imported_server_url = true;
            }
            Some(Value::String(_)) => report.skipped.push(SkippedSetting {
                key: "server_url".to_owned(),
                value: electron_value(settings, "server_url"),
                reason: SkipReason::AlreadySet,
            }),
            Some(other) => report.skipped.push(SkippedSetting {
                key: "server_url".to_owned(),
                value: other.to_string(),
                reason: SkipReason::NotAString,
            }),
        }

        let mut recents = self.recent_servers.clone();
        match settings.get("recent_servers") {
            None | Some(Value::Null) => {}
            Some(Value::Array(entries)) => {
                for (index, entry) in entries.iter().enumerate() {
                    let key = format!("recent_servers[{index}]");
                    match entry {
                        Value::String(url) if recents.contains(url) => {}
                        Value::String(_) if recents.len() >= MAX_RECENT_SERVERS => {
                            report.skipped.push(SkippedSetting {
                                key,
                                value: entry.to_string(),
                                reason: SkipReason::RecentServersFull,
                            });
                        }
                        Value::String(url) => {
                            recents.push(url.clone());
                            report.imported_recent_servers += 1;
                        }
                        other => report.skipped.push(SkippedSetting {
                            key,
                            value: other.to_string(),
                            reason: SkipReason::NotAString,
                        }),
                    }
                }
            }
            Some(other) => report.skipped.push(SkippedSetting {
                key: "recent_servers".to_owned(),
                value: other.to_string(),
                reason: SkipReason::NotAnArray,
            }),
        }
        if recents != self.recent_servers {
            write(
                &self.storage,
                keys::RECENT_SERVERS,
                Some(string_list(&recents)),
            )?;
            self.recent_servers = recents;
        }
        Ok(report)
    }

    fn candidates(&self) -> impl Iterator<Item = &str> {
        self.server_url
            .as_deref()
            .into_iter()
            .chain(self.recent_servers.iter().map(String::as_str))
    }

    fn allowed_protocols(&self) -> Result<BTreeMap<String, Vec<String>>, SettingsError> {
        let unexpected = || SettingsError::UnexpectedValue {
            key: keys::ALLOWED_PROTOCOLS.to_owned(),
            expected: "an object of string arrays",
        };
        let Some(value) = read(&self.storage, keys::ALLOWED_PROTOCOLS)? else {
            return Ok(BTreeMap::new());
        };
        let Value::Object(object) = value else {
            return Err(unexpected());
        };
        object
            .into_iter()
            .map(|(origin, schemes)| {
                strings_of(schemes)
                    .map(|schemes| (origin, schemes))
                    .ok_or_else(unexpected)
            })
            .collect()
    }
}

pub_structs! {
    /// What [`SettingsStore::import_electron_settings`] did.
    #[derive(Debug, Clone, PartialEq, Eq, Default)]
    pub struct ElectronImportReport {
        pub imported_server_url: bool => "Whether `server_url` became the saved server.",
        pub imported_recent_servers: usize => "How many recent servers were added.",
        pub skipped: Vec<SkippedSetting> => "Values that were not imported, and why.",
    }
    /// One Electron setting that was not imported.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct SkippedSetting {
        pub key: String => "The Electron key, with an index for list entries (`recent_servers[2]`).",
        pub value: String => "The value as JSON text.",
        pub reason: SkipReason => "Why it was skipped.",
    }
}

pub_enums! {
    /// Why an Electron setting was not imported.
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum SkipReason {
        NotAString => "The value is not a string.",
        NotAnArray => "The value is not an array.",
        AlreadySet => "The native store already has a saved server.",
        RecentServersFull => "The recent-server list is already at [`MAX_RECENT_SERVERS`].",
    }
}

fn with_recent(url: &str, existing: &[String]) -> Vec<String> {
    std::iter::once(url)
        .chain(
            existing
                .iter()
                .map(String::as_str)
                .filter(|recent| *recent != url),
        )
        .take(MAX_RECENT_SERVERS)
        .map(str::to_owned)
        .collect()
}

fn same_origin(saved: &str, target: Option<&str>) -> bool {
    target.is_some_and(|target| origin_identity(saved).as_deref() == Some(target))
}

fn electron_value(settings: &Map<String, Value>, key: &str) -> String {
    settings.get(key).map(Value::to_string).unwrap_or_default()
}

fn string_list(values: &[String]) -> Value {
    Value::Array(values.iter().cloned().map(Value::String).collect())
}

fn strings_of(value: Value) -> Option<Vec<String>> {
    let Value::Array(entries) = value else {
        return None;
    };
    entries
        .into_iter()
        .map(|entry| match entry {
            Value::String(text) => Some(text),
            _ => None,
        })
        .collect()
}

fn read(storage: &impl SettingsStorage, key: &str) -> Result<Option<Value>, SettingsError> {
    storage.get(key).map_err(|source| SettingsError::Storage {
        key: key.to_owned(),
        source,
    })
}

fn write(
    storage: &impl SettingsStorage,
    key: &str,
    value: Option<Value>,
) -> Result<(), SettingsError> {
    storage
        .set(key, value)
        .map_err(|source| SettingsError::Storage {
            key: key.to_owned(),
            source,
        })
}

fn read_string(storage: &impl SettingsStorage, key: &str) -> Result<Option<String>, SettingsError> {
    match read(storage, key)? {
        None => Ok(None),
        Some(Value::String(text)) => Ok(Some(text)),
        Some(_) => Err(SettingsError::UnexpectedValue {
            key: key.to_owned(),
            expected: "a string",
        }),
    }
}

fn read_string_list(
    storage: &impl SettingsStorage,
    key: &str,
) -> Result<Option<Vec<String>>, SettingsError> {
    read(storage, key)?
        .map(|value| {
            strings_of(value).ok_or_else(|| SettingsError::UnexpectedValue {
                key: key.to_owned(),
                expected: "an array of strings",
            })
        })
        .transpose()
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;
    use std::collections::HashMap;
    use std::rc::Rc;

    use serde_json::json;

    use super::*;

    #[derive(Debug, Clone, Default)]
    struct MemoryStorage {
        values: Rc<RefCell<HashMap<String, Value>>>,
        fail_writes: Rc<RefCell<bool>>,
    }

    impl SettingsStorage for MemoryStorage {
        fn get(&self, key: &str) -> Result<Option<Value>, SettingsStorageError> {
            Ok(self.values.borrow().get(key).cloned())
        }
        fn set(&self, key: &str, value: Option<Value>) -> Result<(), SettingsStorageError> {
            if *self.fail_writes.borrow() {
                return Err(SettingsStorageError {
                    message: "disk full".into(),
                });
            }
            let mut vals = self.values.borrow_mut();
            if let Some(v) = value {
                vals.insert(key.into(), v);
            } else {
                vals.remove(key);
            }
            Ok(())
        }
    }

    #[test]
    fn recents_protocols_suppression_and_import() {
        let mem = MemoryStorage::default();
        let mut s = SettingsStore::load(mem.clone()).unwrap();
        for h in ["a", "b", "c", "d", "e", "f", "c"] {
            s.remember_recent_server(&format!("https://{h}.example.com"))
                .unwrap();
        }
        assert_eq!(s.recent_servers().len(), MAX_RECENT_SERVERS);
        assert_eq!(s.recent_servers()[0], "https://c.example.com");

        let saved = "https://omnigent.example.com/omnigent";
        s.set_server_url(Some(saved.into())).unwrap();
        assert_eq!(
            s.known_server_url("https://omnigent.example.com"),
            Some(saved)
        );
        s.allow_protocol("VSCode", "https://one.example.com")
            .unwrap();
        assert!(
            s.is_protocol_allowed("vscode", "https://one.example.com")
                .unwrap()
        );
        assert!(
            !s.is_protocol_allowed("vscode", "https://two.example.com")
                .unwrap()
        );

        assert!(
            s.suppress_auto_opening_oidc_server("https://OMNIGENT.example.com/omnigent/")
                .unwrap()
        );
        assert_eq!(s.auto_open_server_url().unwrap(), None);
        s.connection_succeeded().unwrap();
        assert_eq!(s.auto_open_server_url().unwrap(), Some(saved));
        assert!(s.stop_auto_opening_oidc_server(saved).unwrap());
        assert_eq!(s.server_url(), None);

        *mem.fail_writes.borrow_mut() = true;
        assert!(matches!(
            s.set_server_url(Some("https://a.example.com".into())),
            Err(SettingsError::Storage { .. })
        ));
        assert_eq!(s.server_url(), None);

        let mut imp = SettingsStore::load(MemoryStorage::default()).unwrap();
        imp.remember_recent_server("https://native.example.com")
            .unwrap();
        let rep = imp.import_electron_settings(&json!({
            "server_url": "http://localhost:8000/",
            "recent_servers": ["http://localhost:8000/", 7, "https://b.example.com", "https://c.example.com", "https://d.example.com", "https://e.example.com"]
        })).unwrap();
        assert!(rep.imported_server_url && rep.imported_recent_servers == 4);
        assert_eq!(
            rep.skipped.iter().map(|x| x.reason).collect::<Vec<_>>(),
            [SkipReason::NotAString, SkipReason::RecentServersFull]
        );
        assert_eq!(
            imp.import_electron_settings(&json!([])),
            Err(SettingsError::ImportNotAnObject)
        );
    }
}
