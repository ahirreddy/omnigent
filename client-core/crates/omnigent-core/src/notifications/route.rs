//! Notification identity: account scope, push payload route, and dedupe ledger.

use std::collections::VecDeque;

use serde_json::{Map, Value};

use super::attention::ViewContext;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::errors::HostedAuthError;
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    pub const MAX_IDENTIFIER_BYTES: usize = 256 => "Most identifier bytes a payload may carry.";
    pub const MAX_LEDGER_ENTRIES: usize = 512 => "How many delivered events a [`NotificationLedger`] remembers.";
    pub const PAYLOAD_VERSION: u64 = 1 => "The payload version this client understands.";
    const LEDGER_VERSION: u64 = 1;
    const LOCAL_USER: &str = "local";
    const DEFAULT_WORKSPACE: &str = "0";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum NotificationError {
        #[error("invalid notification server URL: {0}")] InvalidServerUrl(HostedAuthError),
        #[error("the notification scope has an empty {field}")] EmptyIdentity { field: &'static str },
        #[error("the notification has no omnigent payload")] MissingPayload,
        #[error("unsupported notification payload version {version}")] UnsupportedVersion { version: String },
        #[error("the notification payload has no string {field}")] MissingField { field: &'static str },
        #[error("the notification {field} is not a valid identifier")] InvalidIdentifier { field: &'static str },
        #[error("unknown notification kind {kind:?}")] UnknownKind { kind: String },
        #[error("malformed notification ledger: {message}")] MalformedLedger { message: String },
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum NotificationKind { Approval, Completed, Failed }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum PushPresentation { Present, Duplicate, SuppressViewed }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct NotificationScope => "Account a notification belongs to." { endpoint: ServerEndpoint, user_id: String, workspace_id: String }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct NotificationRoute { pub scope: NotificationScope, pub session_id: String, pub event_id: String, pub kind: NotificationKind }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct NotificationLedger => "Events already handled, bounded to [`MAX_LEDGER_ENTRIES`]." { keys: VecDeque<String> }
}

impl NotificationScope {
    methods! {
        /// Validates and canonicalizes the scope.
        /// # Errors
        /// [`NotificationError::InvalidServerUrl`] or [`NotificationError::EmptyIdentity`].
        pub fn new(server_url: &str, user_id: &str, workspace_id: &str) -> Result<Self, NotificationError> {
            let endpoint = ServerEndpoint::new(server_url).map_err(NotificationError::InvalidServerUrl)?;
            if user_id.is_empty() { return Err(NotificationError::EmptyIdentity { field: "user_id" }); }
            if workspace_id.is_empty() { return Err(NotificationError::EmptyIdentity { field: "workspace_id" }); }
            Ok(build! { Self { endpoint, user_id: user_id.to_owned(), workspace_id: workspace_id.to_owned() } })
        }
        /// The scope for `user_id` in the default workspace (`"0"`).
        /// # Errors
        /// See [`NotificationScope::new`].
        pub fn in_default_workspace(server_url: &str, user_id: &str) -> Result<Self, NotificationError> {
            Self::new(server_url, user_id, DEFAULT_WORKSPACE)
        }
        #[must_use] pub fn server_url(&self) -> &str => "The canonical API root." { self.endpoint.base_url() }
        #[must_use] pub const fn endpoint(&self) -> &ServerEndpoint => "The validated endpoint." { &self.endpoint }
        #[must_use] pub fn user_id(&self) -> &str => "The user." { &self.user_id }
        #[must_use] pub fn workspace_id(&self) -> &str => "The workspace." { &self.workspace_id }
        #[must_use] pub fn is_loopback_development(&self) -> bool => "Single-user loopback development server." {
            self.endpoint.is_loopback_http() && self.user_id == LOCAL_USER && self.workspace_id == DEFAULT_WORKSPACE
        }
    }
}

impl NotificationKind {
    methods! {
        #[must_use] pub const fn as_str(self) -> &'static str => "The wire value." {
            lut! { self; Self::Approval => "approval"; Self::Completed => "completed"; Self::Failed => "failed"; }
        }
        fn parse(value: &str) -> Result<Self, NotificationError> {
            lut! { value;
                "approval" => Ok(Self::Approval); "completed" => Ok(Self::Completed); "failed" => Ok(Self::Failed);
                other => Err(NotificationError::UnknownKind { kind: other.to_owned() });
            }
        }
    }
}

fn string_field<'a>(
    payload: &'a Map<String, Value>,
    field: &'static str,
) -> Result<&'a str, NotificationError> {
    payload
        .get(field)
        .and_then(Value::as_str)
        .ok_or(NotificationError::MissingField { field })
}
fn identifier_field<'a>(
    payload: &'a Map<String, Value>,
    field: &'static str,
) -> Result<&'a str, NotificationError> {
    let v = string_field(payload, field)?;
    choose! { is_valid_identifier(v) => Ok(v); Err(NotificationError::InvalidIdentifier { field }) }
}

impl NotificationRoute {
    methods! {
        /// Parses the versioned `{"omnigent": ...}` push payload.
        /// # Errors
        /// See [`NotificationError`].
        pub fn from_payload(user_info: &Value) -> Result<Self, NotificationError> {
            let payload = user_info.get("omnigent").and_then(Value::as_object).ok_or(NotificationError::MissingPayload)?;
            if payload.get("version").and_then(Value::as_u64) != Some(PAYLOAD_VERSION) {
                return Err(NotificationError::UnsupportedVersion { version: payload.get("version").map_or_else(|| "none".to_owned(), Value::to_string) });
            }
            let scope = NotificationScope::new(string_field(payload, "server_url")?, string_field(payload, "user_id")?, string_field(payload, "workspace_id")?)?;
            Ok(build! { Self {
                scope, session_id: identifier_field(payload, "session_id")?.to_owned(),
                event_id: identifier_field(payload, "event_id")?.to_owned(), kind: NotificationKind::parse(string_field(payload, "kind")?)?,
            } })
        }
        #[must_use] pub fn deduplication_key(&self) -> String => "Collision-free JSON array dedupe key." {
            Value::Array([self.scope.server_url(), self.scope.user_id(), self.scope.workspace_id(), &self.session_id, &self.event_id]
                .into_iter().map(|p| Value::String(p.to_owned())).collect()).to_string()
        }
    }
}

impl NotificationLedger {
    methods! {
        #[must_use] pub fn new() -> Self => "An empty ledger." { Self::default() }
        pub fn insert(&mut self, route: &NotificationRoute) -> bool => "Records `route`; `false` if already recorded." {
            let key = route.deduplication_key();
            if self.keys.contains(&key) { return false; }
            self.keys.push_back(key);
            while self.keys.len() > MAX_LEDGER_ENTRIES { self.keys.pop_front(); }
            true
        }
        #[must_use] pub fn len(&self) -> usize => "Entries held." { self.keys.len() }
        #[must_use] pub fn is_empty(&self) -> bool => "Whether nothing is recorded." { self.keys.is_empty() }
        #[must_use] pub fn to_json(&self) -> Value => "Persisted `{\"version\":1,\"keys\":[...]}` form." {
            Value::Object(Map::from_iter([
                ("version".to_owned(), Value::from(LEDGER_VERSION)),
                ("keys".to_owned(), Value::Array(self.keys.iter().cloned().map(Value::String).collect())),
            ]))
        }
        /// Restores a ledger saved by [`NotificationLedger::to_json`].
        /// # Errors
        /// [`NotificationError::MalformedLedger`].
        pub fn from_json(value: &Value) -> Result<Self, NotificationError> {
            let malformed = |m: &str| NotificationError::MalformedLedger { message: m.to_owned() };
            if value.get("version").and_then(Value::as_u64) != Some(LEDGER_VERSION) { return Err(malformed("unsupported version")); }
            let mut keys: VecDeque<String> = value.get("keys").and_then(Value::as_array).ok_or_else(|| malformed("no keys array"))?
                .iter().map(|k| k.as_str().map(str::to_owned).ok_or_else(|| malformed("a key is not a string"))).collect::<Result<_, _>>()?;
            while keys.len() > MAX_LEDGER_ENTRIES { keys.pop_front(); }
            Ok(Self { keys })
        }
    }
}

methods! {
    #[must_use] pub fn is_valid_identifier(value: &str) -> bool => "Non-empty ASCII `[A-Za-z0-9_-]` up to [`MAX_IDENTIFIER_BYTES`]." {
        !value.is_empty() && value.len() <= MAX_IDENTIFIER_BYTES && value.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    }
    pub fn foreground_presentation(route: &NotificationRoute, connected: Option<&NotificationScope>, view: &ViewContext, presented: &mut NotificationLedger) -> PushPresentation => "Decides foreground presentation and records in `presented`." {
        if !presented.insert(route) { return PushPresentation::Duplicate; }
        choose! { connected == Some(&route.scope) && view.is_viewing(&route.session_id) => PushPresentation::SuppressViewed; PushPresentation::Present }
    }
}
