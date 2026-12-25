//! The platform-independent half of the shells' settings store.

use std::collections::BTreeMap;

use serde_json::{Map, Value};

use crate::config::origin_identity;
use crate::macros::{lut, methods, pub_consts, pub_enums, pub_structs};

/// The storage keys, shared with the Swift `SettingsStore`.
pub mod keys {
    crate::macros::pub_consts! {
        pub const SERVER_URL: &str = "omnigent.serverURL" => "The saved server URL (`String`).";
        pub const RECENT_SERVERS: &str = "omnigent.recentServers" => "Recent server URLs, most recent first (`[String]`).";
        pub const ALLOWED_PROTOCOLS: &str = "omnigent.allowedProtocols" => "Protocol-handler grants, origin to schemes (`[String: [String]]`).";
        pub const AUTO_OPEN_SUPPRESSED_SERVER: &str = "omnigent.autoOpenSuppressedServer" => "The saved server whose last sign-in was refused (`String`).";
    }
}

pub_consts! {
    pub const MAX_RECENT_SERVERS: usize = 5 => "How many recent servers are kept.";
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] #[error("{message}")] pub struct SettingsStorageError { pub message: String }
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct ElectronImportReport { pub imported_server_url: bool, pub imported_recent_servers: usize, pub skipped: Vec<SkippedSetting> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SkippedSetting { pub key: String, pub value: String, pub reason: SkipReason }
    /// The user's server settings over a host store.
    #[derive(Debug)] pub struct SettingsStore<S> { storage: S, server_url: Option<String>, recent_servers: Vec<String> }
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
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum SettingsError {
        #[error("settings storage failed for {key}: {source}")] Storage { key: String, #[source] source: SettingsStorageError },
        #[error("stored setting {key} is not {expected}")] UnexpectedValue { key: String, expected: &'static str },
        #[error("the settings to import are not a JSON object")] ImportNotAnObject,
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum SkipReason { NotAString, NotAnArray, AlreadySet, RecentServersFull }
}

impl<S: SettingsStorage> SettingsStore<S> {
    methods! {
        pub fn load(storage: S) -> Result<Self, SettingsError> => "Loads the saved server and recents.\n# Errors\n[`SettingsError`] when storage fails or holds a value of the wrong type." {
            let server_url = read_string(&storage, keys::SERVER_URL)?;
            let recent_servers = read_string_list(&storage, keys::RECENT_SERVERS)?.unwrap_or_default();
            Ok(Self { storage, server_url, recent_servers })
        }
        pub const fn storage(&self) -> &S => "The host store." { &self.storage }
        #[must_use] pub fn server_url(&self) -> Option<&str> => "The saved (default) server URL." { self.server_url.as_deref() }
        #[must_use] pub fn recent_servers(&self) -> &[String] => "Recent server URLs, most recent first, at most [`MAX_RECENT_SERVERS`]." { &self.recent_servers }
        pub fn set_server_url(&mut self, url: Option<String>) -> Result<(), SettingsError> => "Saves (or clears) the server URL.\n# Errors\n[`SettingsError`] when storage fails; the cached value is unchanged then." {
            write(&self.storage, keys::SERVER_URL, url.clone().map(Value::String))?;
            self.server_url = url;
            let suppressed = read_string(&self.storage, keys::AUTO_OPEN_SUPPRESSED_SERVER)?;
            if suppressed.is_some() && suppressed != self.server_url { write(&self.storage, keys::AUTO_OPEN_SUPPRESSED_SERVER, None)?; }
            Ok(())
        }
        pub fn remember_recent_server(&mut self, url: &str) -> Result<(), SettingsError> => "Records `url` at the head of the recents, de-duplicated and capped at [`MAX_RECENT_SERVERS`].\n# Errors\n[`SettingsError`] when storage fails; the cached list is unchanged then." {
            let recents = with_recent(url, &self.recent_servers);
            write(&self.storage, keys::RECENT_SERVERS, Some(string_list(&recents)))?;
            self.recent_servers = recents;
            Ok(())
        }
        pub fn stop_auto_opening_matching(&mut self, matches: impl FnOnce(&str) -> bool) -> Result<bool, SettingsError> => "Clears the saved server when `matches` accepts it.\n# Errors\n[`SettingsError`] when storage fails." {
            match self.server_url.as_deref() {
                Some(saved) if matches(saved) => { self.set_server_url(None)?; Ok(true) }
                _ => Ok(false),
            }
        }
        pub fn stop_auto_opening_oidc_server(&mut self, server_url: &str) -> Result<bool, SettingsError> => "After signing out of an OIDC server, stops reopening it on launch.\n# Errors\n[`SettingsError`] when storage fails." {
            let target = origin_identity(server_url);
            self.stop_auto_opening_matching(|saved| same_origin(saved, target.as_deref()))
        }
        pub fn suppress_auto_opening_oidc_server(&mut self, server_url: &str) -> Result<bool, SettingsError> => "After an OIDC server refuses a sign-in, keeps it as the Connect prefill but stops reopening it on launch.\n# Errors\n[`SettingsError`] when storage fails." {
            let target = origin_identity(server_url);
            let Some(saved) = self.server_url.as_deref().filter(|s| same_origin(s, target.as_deref())) else { return Ok(false); };
            write(&self.storage, keys::AUTO_OPEN_SUPPRESSED_SERVER, Some(Value::String(saved.to_owned())))?;
            Ok(true)
        }
        pub fn auto_open_server_url(&self) -> Result<Option<&str>, SettingsError> => "The saved server to open on launch; `None` when there is none or its sign-in was refused.\n# Errors\n[`SettingsError`] when storage fails." {
            let suppressed = read_string(&self.storage, keys::AUTO_OPEN_SUPPRESSED_SERVER)?;
            Ok(self.server_url.as_deref().filter(|s| suppressed.as_deref() != Some(*s)))
        }
        pub fn connection_succeeded(&mut self) -> Result<(), SettingsError> => "A server loaded: a refusal recorded for it no longer applies.\n# Errors\n[`SettingsError`] when storage fails." {
            write(&self.storage, keys::AUTO_OPEN_SUPPRESSED_SERVER, None)
        }
        #[must_use] pub fn known_server_url(&self, origin: &str) -> Option<&str> => "The recorded URL of a server the user connected to whose origin is `origin`, the saved server first, then recents." {
            self.candidates().find(|c| origin_identity(c).as_deref() == Some(origin))
        }
        #[must_use] pub fn known_origins(&self) -> Vec<String> => "Origins of every server the user connected to, in order, without duplicates." {
            let mut origins: Vec<String> = Vec::new();
            for origin in self.candidates().filter_map(origin_identity) { if !origins.contains(&origin) { origins.push(origin); } }
            origins
        }
        pub fn is_protocol_allowed(&self, scheme: &str, origin: &str) -> Result<bool, SettingsError> => "Whether the user allowed `origin` to open `scheme` links.\n# Errors\n[`SettingsError`] when storage fails or holds a value of the wrong type." {
            let scheme = scheme.to_lowercase();
            Ok(self.allowed_protocols()?.get(origin).is_some_and(|s| s.contains(&scheme)))
        }
        pub fn allow_protocol(&mut self, scheme: &str, origin: &str) -> Result<(), SettingsError> => "Allows `origin` to open `scheme` links from now on.\n# Errors\n[`SettingsError`] when storage fails or holds a value of the wrong type." {
            let mut grants = self.allowed_protocols()?;
            let schemes = grants.entry(origin.to_owned()).or_default();
            let scheme = scheme.to_lowercase();
            if !schemes.contains(&scheme) { schemes.push(scheme); }
            let object: Map<String, Value> = grants.into_iter().map(|(o, s)| (o, string_list(&s))).collect();
            write(&self.storage, keys::ALLOWED_PROTOCOLS, Some(Value::Object(object)))
        }
        pub fn import_electron_settings(&mut self, electron: &Value) -> Result<ElectronImportReport, SettingsError> => "Imports the Electron shell's `settings.json` (`server_url`, `recent_servers`).\n# Errors\n[`SettingsError::ImportNotAnObject`], or a storage failure." {
            let Value::Object(settings) = electron else { return Err(SettingsError::ImportNotAnObject); };
            let mut report = ElectronImportReport::default();
            match settings.get("server_url") {
                None | Some(Value::Null) => {}
                Some(Value::String(url)) if self.server_url.is_none() => { self.set_server_url(Some(url.clone()))?; report.imported_server_url = true; }
                Some(Value::String(_)) => report.skipped.push(SkippedSetting { key: "server_url".to_owned(), value: electron_value(settings, "server_url"), reason: SkipReason::AlreadySet }),
                Some(other) => report.skipped.push(SkippedSetting { key: "server_url".to_owned(), value: other.to_string(), reason: SkipReason::NotAString }),
            }
            let mut recents = self.recent_servers.clone();
            match settings.get("recent_servers") {
                None | Some(Value::Null) => {}
                Some(Value::Array(entries)) => {
                    for (i, entry) in entries.iter().enumerate() {
                        let key = format!("recent_servers[{i}]");
                        match entry {
                            Value::String(u) if recents.contains(u) => {}
                            Value::String(_) if recents.len() >= MAX_RECENT_SERVERS => report.skipped.push(SkippedSetting { key, value: entry.to_string(), reason: SkipReason::RecentServersFull }),
                            Value::String(u) => { recents.push(u.clone()); report.imported_recent_servers += 1; }
                            other => report.skipped.push(SkippedSetting { key, value: other.to_string(), reason: SkipReason::NotAString }),
                        }
                    }
                }
                Some(other) => report.skipped.push(SkippedSetting { key: "recent_servers".to_owned(), value: other.to_string(), reason: SkipReason::NotAnArray }),
            }
            if recents != self.recent_servers {
                write(&self.storage, keys::RECENT_SERVERS, Some(string_list(&recents)))?;
                self.recent_servers = recents;
            }
            Ok(report)
        }
        fn candidates(&self) -> impl Iterator<Item = &str> {
            self.server_url.as_deref().into_iter().chain(self.recent_servers.iter().map(String::as_str))
        }
        fn allowed_protocols(&self) -> Result<BTreeMap<String, Vec<String>>, SettingsError> {
            let unexpected = || SettingsError::UnexpectedValue { key: keys::ALLOWED_PROTOCOLS.to_owned(), expected: "an object of string arrays" };
            let Some(value) = read(&self.storage, keys::ALLOWED_PROTOCOLS)? else { return Ok(BTreeMap::new()); };
            let Value::Object(object) = value else { return Err(unexpected()); };
            object.into_iter().map(|(o, s)| strings_of(s).map(|s| (o, s)).ok_or_else(unexpected)).collect()
        }
    }
}

methods! {
    fn with_recent(url: &str, existing: &[String]) -> Vec<String> {
        std::iter::once(url).chain(existing.iter().map(String::as_str).filter(|r| *r != url)).take(MAX_RECENT_SERVERS).map(str::to_owned).collect()
    }
    fn same_origin(saved: &str, target: Option<&str>) -> bool { target.is_some_and(|t| origin_identity(saved).as_deref() == Some(t)) }
    fn electron_value(settings: &Map<String, Value>, key: &str) -> String { settings.get(key).map(Value::to_string).unwrap_or_default() }
    fn string_list(values: &[String]) -> Value { Value::Array(values.iter().cloned().map(Value::String).collect()) }
    fn strings_of(value: Value) -> Option<Vec<String>> {
        let Value::Array(entries) = value else { return None; };
        entries.into_iter().map(|e| lut! { e; Value::String(t) => Some(t); _ => None; }).collect()
    }
    fn read(storage: &impl SettingsStorage, key: &str) -> Result<Option<Value>, SettingsError> {
        storage.get(key).map_err(|source| SettingsError::Storage { key: key.to_owned(), source })
    }
    fn write(storage: &impl SettingsStorage, key: &str, value: Option<Value>) -> Result<(), SettingsError> {
        storage.set(key, value).map_err(|source| SettingsError::Storage { key: key.to_owned(), source })
    }
    fn read_string(storage: &impl SettingsStorage, key: &str) -> Result<Option<String>, SettingsError> {
        lut! { read(storage, key)?;
            None => Ok(None);
            Some(Value::String(text)) => Ok(Some(text));
            Some(_) => Err(SettingsError::UnexpectedValue { key: key.to_owned(), expected: "a string" });
        }
    }
    fn read_string_list(storage: &impl SettingsStorage, key: &str) -> Result<Option<Vec<String>>, SettingsError> {
        read(storage, key)?.map(|v| strings_of(v).ok_or_else(|| SettingsError::UnexpectedValue { key: key.to_owned(), expected: "an array of strings" })).transpose()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, chk, eqs};
    use serde_json::json;
    use std::cell::RefCell;
    use std::collections::HashMap;
    use std::rc::Rc;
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
    methods! {
        #[test] fn recents_protocols_suppression_and_import() {
            let mem = MemoryStorage::default();
            let mut s = SettingsStore::load(mem.clone()).unwrap();
            for h in ["a", "b", "c", "d", "e", "f", "c"] { s.remember_recent_server(&format!("https://{h}.example.com")).unwrap(); }
            let saved = "https://omnigent.example.com/omnigent";
            s.set_server_url(Some(saved.into())).unwrap();
            s.allow_protocol("VSCode", "https://one.example.com").unwrap();
            eqs! { (s.recent_servers().len(), s.recent_servers()[0].as_str()) => (MAX_RECENT_SERVERS, "https://c.example.com"); s.known_server_url("https://omnigent.example.com") => Some(saved); }
            asserts! {
                s.is_protocol_allowed("vscode", "https://one.example.com").unwrap(); !s.is_protocol_allowed("vscode", "https://two.example.com").unwrap();
                s.suppress_auto_opening_oidc_server("https://OMNIGENT.example.com/omnigent/").unwrap(); s.auto_open_server_url().unwrap().is_none();
            }
            s.connection_succeeded().unwrap();
            assert_eq!(s.auto_open_server_url().unwrap(), Some(saved));
            assert!(s.stop_auto_opening_oidc_server(saved).unwrap());
            *mem.fail_writes.borrow_mut() = true;
            chk! { s.set_server_url(Some("https://a.example.com".into())) => Err(SettingsError::Storage { .. }); }
            assert_eq!(s.server_url(), None);
            let mut imp = SettingsStore::load(MemoryStorage::default()).unwrap();
            imp.remember_recent_server("https://native.example.com").unwrap();
            let rep = imp.import_electron_settings(&json!({
                "server_url": "http://localhost:8000/",
                "recent_servers": ["http://localhost:8000/", 7, "https://b.example.com", "https://c.example.com", "https://d.example.com", "https://e.example.com"]
            })).unwrap();
            eqs! {
                (rep.imported_server_url, rep.imported_recent_servers) => (true, 4);
                rep.skipped.iter().map(|x| x.reason).collect::<Vec<_>>() => [SkipReason::NotAString, SkipReason::RecentServersFull];
                imp.import_electron_settings(&json!([])) => Err(SettingsError::ImportNotAnObject);
            }
        }
    }
}
