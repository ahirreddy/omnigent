//! The device's saved copy of what the server returned: each opened session's snapshot and history items, and the session list's rows, so a session seen before opens without network.

use omnigent_protocol::{
    ConversationItem, DecodeError, FromWire, SessionListItem, SessionSnapshot,
};
use serde_json::{Map, Value};
use sha2::{Digest as _, Sha256};

use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs};
use crate::project_settings::ProjectSortMode;
use crate::projects::ProjectSummary;
use crate::reconcile::HistoryItems;
use crate::server_url;

pub_consts! {
    pub const FORMAT_VERSION: u64 = 1 => "The file format this build writes and reads; files of another version are discarded.";
    pub const MAX_CACHE_BYTES: u64 = 512 * 1024 * 1024 => "The most the saved conversations of every server and account may take on disk.";
    const MAX_CONVERSATION_BYTES: usize = 64 * 1024 * 1024;
    pub const MAX_SAVED_ITEMS: usize = 10_000 => "The most items one saved conversation keeps; the oldest go first.";
    pub const CONVERSATIONS_DIR: &str = "conversations" => "The folder of an account's saved conversations.";
    pub const LIST_FILE: &str = "sessions.json" => "The session list's file in an account's folder.";
    pub const LAST_ACCOUNT_FILE: &str = "last-account.json" => "The last-connected account's file in a server's folder.";
    pub const ENDPOINT_FILE: &str = "endpoint.json" => "The API root the server's manifest last named, in its folder.";
    pub const CONVERSATION_ROLE: &str = "a session" => "The role of a session's file, for messages.";
    pub const LIST_ROLE: &str = "the session list" => "The role of the session list's file, for messages.";
    pub const ACCOUNT_ROLE: &str = "the last signed-in account" => "The role of the last-account file, for messages.";
    pub const ENDPOINT_ROLE: &str = "the server's API address" => "The role of the endpoint file, for messages.";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum CacheError {
        #[error("The saved copy of {what} could not be read: {cause}")] Read { what: String, cause: String },
        #[error("The saved copy of {what} could not be written: {cause}")] Write { what: String, cause: String },
        #[error("The saved copy of {what} was damaged and was discarded: {cause}")] Corrupt { what: String, cause: String },
        #[error("The saved copy of {what} could not be encoded: {cause}")] Encode { what: String, cause: String },
    }
}

pub_structs! {
    /// One account on one server: where its saved copy lives under the cache root.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct CacheScope { server: String, account: String }
    #[derive(Debug, Clone, PartialEq)] pub struct SavedConversation { pub saved_at_ms: u64, pub session: SessionSnapshot, pub older: Vec<ConversationItem>, pub newest: Vec<ConversationItem>, pub older_cursor: Option<String> }
    #[derive(Debug, Clone, PartialEq)] pub struct SavedSessionList { pub saved_at_ms: u64, pub rows: Vec<SessionListItem>, pub projects: Option<SavedProjects>, pub viewer_id: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SavedProjects { pub projects: Vec<ProjectSummary>, pub sort: ProjectSortMode }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub struct CachedFile { pub bytes: u64, pub last_used_ms: u64, pub keep: bool }
}

impl CacheScope {
    methods! {
        #[must_use] pub fn new(server_url: &str, user_id: &str) -> Option<Self> => "The scope of `user_id` on `server_url`; `None` for a URL that does not normalize." {
            Some(Self { server: server_key(server_url)?, account: account_key(user_id) })
        }
        #[must_use] pub const fn from_keys(server: String, account: String) -> Self => "A scope from keys already hashed." { Self { server, account } }
        #[must_use] pub fn server_key(&self) -> &str => "The server's folder name." { &self.server }
        #[must_use] pub fn account_key(&self) -> &str => "The account's folder name." { &self.account }
        #[must_use] pub fn account_dir(&self) -> String => "The account's folder, relative to the cache root." { format!("{}/{}", self.server, self.account) }
        #[must_use] pub fn list_path(&self) -> String => "The session list's file." { format!("{}/{LIST_FILE}", self.account_dir()) }
        #[must_use] pub fn conversation_path(&self, session_id: &str) -> String => "`session_id`'s file." { format!("{}/{CONVERSATIONS_DIR}/{}.json", self.account_dir(), hashed(session_id)) }
    }
}

impl SavedConversation {
    methods! {
        #[must_use] pub fn new(saved_at_ms: u64, session: SessionSnapshot, history: HistoryItems, streamed: &[ConversationItem]) -> Self => "What to save of a session the sync holds." {
            let mut newest = history.newest;
            for item in streamed {
                if let Some(slot) = newest.iter_mut().find(|k| k.id == item.id) { slot.clone_from(item); } else { newest.push(item.clone()); }
            }
            Self { saved_at_ms, session, older: history.older, newest, older_cursor: history.cursor }.capped()
        }
        pub fn items(&self) -> impl Iterator<Item = &ConversationItem> => "Every saved item, oldest first." { self.older.iter().chain(&self.newest) }
        pub fn retain_older_from(&mut self, prior: &Self) => "Retains a contiguous older prefix another window already saved." {
            if self.session.id != prior.session.id || self.older_cursor.is_none() { return; }
            let room = MAX_SAVED_ITEMS.saturating_sub(self.older.len() + self.newest.len());
            let Some(first) = self.items().next() else { return; };
            let Some(overlap) = prior.items().position(|i| i.id == first.id) else { return; };
            if room == 0 || overlap == 0 { return; }
            let skipped = overlap.saturating_sub(room);
            let mut prefix: Vec<_> = prior.items().skip(skipped).take(overlap - skipped).cloned().collect();
            self.older_cursor = choose! { skipped == 0 => prior.older_cursor.clone(); prefix.first().map(|i| i.id.clone()) };
            prefix.append(&mut self.older);
            self.older = prefix;
        }
        fn capped(mut self) -> Self {
            let Some(excess) = (self.older.len() + self.newest.len()).checked_sub(MAX_SAVED_ITEMS).filter(|e| *e > 0) else { return self; };
            if excess <= self.older.len() { self.older = self.older.split_off(excess); } else {
                let from_newest = (excess - self.older.len()).min(self.newest.len());
                self.older.clear();
                self.newest = self.newest.split_off(from_newest);
            }
            let oldest = self.items().next().map(|i| i.id.clone());
            self.older_cursor = oldest;
            self
        }
    }
}

impl SavedSessionList {
    methods! {
        pub fn upsert(&mut self, rows: &[SessionListItem]) => "The rows of a later page: a row already saved is replaced in place, a new one appended." {
            for row in rows {
                if let Some(slot) = self.rows.iter_mut().find(|k| k.id == row.id) { slot.clone_from(row); } else { self.rows.push(row.clone()); }
            }
        }
        pub fn remove(&mut self, ids: &[String]) -> bool => "Removes the rows of `ids`; returns whether any was saved." {
            let before = self.rows.len();
            self.rows.retain(|r| !ids.contains(&r.id));
            self.rows.len() != before
        }
    }
}

fn decode_list_of<T: FromWire>(
    what: &str,
    fields: &mut Map<String, Value>,
    key: &str,
) -> Result<Vec<T>, CacheError> {
    let Some(Value::Array(values)) = fields.remove(key) else {
        return Err(corrupt(what, format!("`{key}` is not a list")));
    };
    values
        .into_iter()
        .enumerate()
        .map(|(i, v)| {
            T::from_value(v).map_err(|e| corrupt(what, format!("{key}[{i}]: {}", decode_cause(&e))))
        })
        .collect()
}

methods! {
    fn hashed(text: &str) -> String {
        const HEX: &[u8; 16] = b"0123456789abcdef";
        let mut hex = String::with_capacity(32);
        for byte in Sha256::digest(text.as_bytes()).iter().take(16) {
            for nibble in [byte >> 4, byte & 0x0F] {
                if let Some(digit) = HEX.get(usize::from(nibble)) { hex.push(char::from(*digit)); }
            }
        }
        hex
    }
    #[must_use] pub fn server_key(server_url: &str) -> Option<String> => "The folder name of `server_url`'s saved copy." {
        let url = server_url::normalize(server_url, true).ok()?;
        let url = choose! { server_url::is_databricks_workspace(&url) => server_url::databricks_api_root(&url); url };
        Some(hashed(&server_url::display(&url)))
    }
    #[must_use] pub fn account_key(user_id: &str) -> String => "The folder name of `user_id`'s saved copy on one server." { hashed(user_id) }
    #[must_use] pub fn last_account_path(server_key: &str) -> String => "The last-connected account's file of the server whose key is `server_key`." { format!("{server_key}/{LAST_ACCOUNT_FILE}") }
    #[must_use] pub fn endpoint_path(server_key: &str) -> String => "The API root the manifest of the server whose key is `server_key` named last." { format!("{server_key}/{ENDPOINT_FILE}") }
    fn encode_error(what: &str, error: &serde_json::Error) -> CacheError { CacheError::Encode { what: what.to_owned(), cause: format!("{:?} error", error.classify()) } }
    fn corrupt(what: &str, cause: impl Into<String>) -> CacheError { CacheError::Corrupt { what: what.to_owned(), cause: cause.into() } }
    fn decode_cause(error: &DecodeError) -> String {
        lut! { error;
            DecodeError::Syntax { .. } => "not valid JSON".to_owned();
            DecodeError::NotAnObject { context } => format!("{context} is not an object");
            DecodeError::MissingField { context, field } => format!("{context} has no usable `{field}`");
            DecodeError::Invalid { context, .. } => format!("{context} has an unexpected shape");
        }
    }
    fn envelope(saved_at_ms: u64) -> Map<String, Value> {
        let mut fields = Map::new();
        fields.insert("version".to_owned(), Value::from(FORMAT_VERSION));
        fields.insert("saved_at_ms".to_owned(), Value::from(saved_at_ms));
        fields
    }
    fn to_bytes(what: &str, fields: Map<String, Value>) -> Result<Vec<u8>, CacheError> {
        serde_json::to_vec(&Value::Object(fields)).map_err(|e| encode_error(what, &e))
    }
    fn open_envelope(what: &str, bytes: &[u8]) -> Result<(Map<String, Value>, u64), CacheError> {
        let value: Value = serde_json::from_slice(bytes)
            .map_err(|e| corrupt(what, format!("{:?} error at line {}, column {}", e.classify(), e.line(), e.column())))?;
        let Value::Object(mut fields) = value else { return Err(corrupt(what, "the file is not a JSON object")); };
        match fields.remove("version").and_then(|v| v.as_u64()) {
            Some(FORMAT_VERSION) => {}
            Some(v) => return Err(corrupt(what, format!("format version {v}"))),
            None => return Err(corrupt(what, "no format version")),
        }
        let saved_at_ms = fields.remove("saved_at_ms").and_then(|v| v.as_u64()).ok_or_else(|| corrupt(what, "no save time"))?;
        Ok((fields, saved_at_ms))
    }
    pub fn encode_conversation(saved: &SavedConversation) -> Result<Vec<u8>, CacheError> => "A saved conversation's file.\n# Errors\n[`CacheError::Encode`] when a part does not encode." {
        encode_conversation_with_limit(saved, MAX_CONVERSATION_BYTES)
    }
    fn encode_conversation_with_limit(saved: &SavedConversation, limit: usize) -> Result<Vec<u8>, CacheError> {
        #[derive(serde::Serialize)]
        struct File<'a> { version: u64, saved_at_ms: u64, session: &'a SessionSnapshot, older: &'a [ConversationItem], newest: &'a [ConversationItem], older_cursor: Option<&'a str> }
        let (mut skipped, count) = (0, saved.older.len() + saved.newest.len());
        loop {
            let older = saved.older.get(skipped..).unwrap_or_default();
            let newest = saved.newest.get(skipped.saturating_sub(saved.older.len())..).unwrap_or_default();
            let older_cursor = choose! { skipped == 0 => saved.older_cursor.as_deref(); older.first().or_else(|| newest.first()).map(|i| i.id.as_str()) };
            let file = build! { File { version: FORMAT_VERSION, saved_at_ms: saved.saved_at_ms, session: &saved.session, older, newest, older_cursor } };
            let bytes = serde_json::to_vec(&file).map_err(|e| encode_error(CONVERSATION_ROLE, &e))?;
            if bytes.len() <= limit { return Ok(bytes); }
            let remaining = count - skipped;
            if remaining == 0 { return Err(CacheError::Encode { what: CONVERSATION_ROLE.to_owned(), cause: "session metadata exceeds the cache limit".to_owned() }); }
            skipped = count - (remaining.saturating_mul(limit) / bytes.len()).min(remaining - 1);
        }
    }
    pub fn decode_conversation(bytes: &[u8], session_id: &str) -> Result<SavedConversation, CacheError> => "Decodes `session_id`'s saved conversation.\n# Errors\n[`CacheError::Corrupt`] for a file that is not this format, or holds another session." {
        let what = CONVERSATION_ROLE;
        let (mut fields, saved_at_ms) = open_envelope(what, bytes)?;
        let session = SessionSnapshot::from_value(fields.remove("session").unwrap_or(Value::Null))
            .map_err(|e| corrupt(what, format!("session: {}", decode_cause(&e))))?;
        if session.id != session_id { return Err(corrupt(what, "the file holds another session")); }
        let (older, newest) = (decode_list_of(what, &mut fields, "older")?, decode_list_of(what, &mut fields, "newest")?);
        let older_cursor = match fields.remove("older_cursor") {
            None | Some(Value::Null) => None,
            Some(Value::String(c)) if !c.is_empty() => Some(c),
            Some(_) => return Err(corrupt(what, "`older_cursor` is not a cursor")),
        };
        Ok(build! { SavedConversation { saved_at_ms, session, older, newest, older_cursor } })
    }
    pub fn encode_list(list: &SavedSessionList) -> Result<Vec<u8>, CacheError> => "A saved session list's file.\n# Errors\n[`CacheError::Encode`] when a row does not encode." {
        #[derive(serde::Serialize)]
        struct Project<'a> { id: Option<&'a str>, name: &'a str, icon: Option<&'a str>, muted: bool }
        #[derive(serde::Serialize)]
        struct File<'a> {
            version: u64,
            saved_at_ms: u64,
            rows: &'a [SessionListItem],
            #[serde(skip_serializing_if = "Option::is_none")]
            viewer_id: Option<&'a str>,
            #[serde(skip_serializing_if = "Option::is_none")]
            projects: Option<Vec<Project<'a>>>,
            #[serde(skip_serializing_if = "Option::is_none")]
            project_sort: Option<&'static str>,
        }
        let projects = list.projects.as_ref().map(|saved| {
            saved.projects.iter().map(|p| Project { id: p.id.as_deref(), name: &p.name, icon: p.icon.as_deref(), muted: p.muted }).collect()
        });
        let project_sort = list.projects.as_ref().map(|saved| {
            lut! { saved.sort; ProjectSortMode::Alphabetical => "alphabetical"; ProjectSortMode::Manual => "manual"; }
        });
        let file = File {
            version: FORMAT_VERSION, saved_at_ms: list.saved_at_ms, rows: &list.rows,
            viewer_id: list.viewer_id.as_deref(), projects, project_sort,
        };
        serde_json::to_vec(&file).map_err(|e| encode_error(LIST_ROLE, &e))
    }
    pub fn decode_list(bytes: &[u8]) -> Result<SavedSessionList, CacheError> => "Decodes a saved session list.\n# Errors\n[`CacheError::Corrupt`] for a file that is not this format." {
        let what = LIST_ROLE;
        let (mut fields, saved_at_ms) = open_envelope(what, bytes)?;
        let (rows, projects) = (decode_list_of(what, &mut fields, "rows")?, decode_projects(&mut fields)?);
        let viewer_id = match fields.remove("viewer_id") {
            None | Some(Value::Null) => None,
            Some(Value::String(v)) => Some(v),
            Some(_) => return Err(corrupt(what, "`viewer_id` is not a string")),
        };
        Ok(build! { SavedSessionList { saved_at_ms, rows, projects, viewer_id } })
    }
    fn decode_projects(fields: &mut Map<String, Value>) -> Result<Option<SavedProjects>, CacheError> {
        let what = LIST_ROLE;
        let Some(projects) = fields.remove("projects") else { return Ok(None); };
        let Value::Array(projects) = projects else { return Err(corrupt(what, "`projects` is not a list")); };
        let text = |p: &Value, k: &str| p.get(k).and_then(Value::as_str).map(str::to_owned);
        let projects = projects.iter().enumerate().map(|(i, p)| {
            let name = text(p, "name").ok_or_else(|| corrupt(what, format!("projects[{i}] has no usable `name`")))?;
            Ok(ProjectSummary { id: text(p, "id"), name, icon: text(p, "icon"), muted: p.get("muted").and_then(Value::as_bool) == Some(true) })
        }).collect::<Result<Vec<_>, CacheError>>()?;
        let sort = match fields.remove("project_sort").as_ref().and_then(Value::as_str) {
            Some("alphabetical") => ProjectSortMode::Alphabetical,
            Some("manual") => ProjectSortMode::Manual,
            _ => return Err(corrupt(what, "no usable `project_sort`")),
        };
        Ok(Some(SavedProjects { projects, sort }))
    }
    fn encode_string_field(what: &str, key: &str, value: &str, saved_at_ms: u64) -> Result<Vec<u8>, CacheError> {
        let mut fields = envelope(saved_at_ms);
        fields.insert(key.to_owned(), Value::String(value.to_owned()));
        to_bytes(what, fields)
    }
    pub fn encode_last_account(account_key: &str, saved_at_ms: u64) -> Result<Vec<u8>, CacheError> => "The last-account file naming `account_key`.\n# Errors\n[`CacheError::Encode`] when it does not encode." {
        encode_string_field(ACCOUNT_ROLE, "account", account_key, saved_at_ms)
    }
    pub fn decode_last_account(bytes: &[u8]) -> Result<String, CacheError> => "The account key a last-account file names.\n# Errors\n[`CacheError::Corrupt`] for a file that is not this format or names no account folder." {
        let (mut fields, _) = open_envelope(ACCOUNT_ROLE, bytes)?;
        match fields.remove("account") {
            Some(Value::String(a)) if a.len() == 32 && a.bytes().all(|b| b.is_ascii_hexdigit()) => Ok(a),
            _ => Err(corrupt(ACCOUNT_ROLE, "no account folder")),
        }
    }
    pub fn encode_endpoint(base_url: &str, saved_at_ms: u64) -> Result<Vec<u8>, CacheError> => "The endpoint file naming `base_url`.\n# Errors\n[`CacheError::Encode`] when it does not encode." {
        encode_string_field(ENDPOINT_ROLE, "base_url", base_url, saved_at_ms)
    }
    pub fn decode_endpoint(bytes: &[u8]) -> Result<String, CacheError> => "The API root an endpoint file names.\n# Errors\n[`CacheError::Corrupt`] for a file that is not this format or names no address." {
        let (mut fields, _) = open_envelope(ENDPOINT_ROLE, bytes)?;
        match fields.remove("base_url") {
            Some(Value::String(u)) if !u.is_empty() => Ok(u),
            _ => Err(corrupt(ENDPOINT_ROLE, "no address")),
        }
    }
    #[must_use] pub fn evictions(files: &[CachedFile], cap: u64) -> Vec<usize> => "The indexes of the `files` to delete, the least recently used first, so the rest take at most `cap` bytes." {
        let mut total = files.iter().fold(0_u64, |t, f| t.saturating_add(f.bytes));
        if total <= cap { return Vec::new(); }
        let mut candidates: Vec<(usize, &CachedFile)> = files.iter().enumerate().filter(|(_, f)| !f.keep).collect();
        candidates.sort_by_key(|(i, f)| (f.last_used_ms, *i));
        let mut evicted = Vec::new();
        for (i, f) in candidates {
            if total <= cap { break; }
            total = total.saturating_sub(f.bytes);
            evicted.push(i);
        }
        evicted
    }
}

#[cfg(test)]
#[path = "message_cache_tests.rs"]
mod tests;
