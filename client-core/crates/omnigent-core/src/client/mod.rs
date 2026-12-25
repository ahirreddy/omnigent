//! Client core owning session state and REST operations over [`HttpTransport`].

#![allow(
    clippy::significant_drop_tightening,
    reason = "each operation applies its state changes under one guard so they land atomically"
)]
#![allow(
    clippy::future_not_send,
    reason = "Send-ness follows the host transport; WASM transports are !Send by design"
)]
#![allow(
    clippy::missing_errors_doc,
    reason = "SessionError documents failure modes centrally"
)]
#![allow(
    missing_docs,
    reason = "self-describing record fields and enum variants"
)]
#![allow(
    clippy::redundant_pub_crate,
    reason = "crate-internal helpers of private modules; pub trips unreachable_pub"
)]
#![allow(
    clippy::struct_excessive_bools,
    reason = "records mirror independent wire flags one to one"
)]
#![cfg_attr(
    test,
    allow(clippy::too_many_lines, reason = "consolidated test cases")
)]

macro_rules! dispatch {
    ($this:expr, $expr:expr) => {{
        let result = $expr;
        $this.dispatch();
        result
    }};
}
macro_rules! dispatched {
    ($this:expr, { $($body:tt)* }) => { dispatch!($this, async { $($body)* }.await) };
}
macro_rules! client_enums {
    ($($tt:tt)*) => { $crate::macros::pub_enums! { $($tt)* } };
}
macro_rules! json_fields {
    ($($k:literal => $v:expr),* $(,)?; $($ok:literal => $ov:expr),* $(,)?) => {{
        let mut map = ::serde_json::Map::new();
        $(map.insert($k.to_owned(), ::serde_json::json!($v));)*
        $(if let Some(v) = $ov { map.insert($ok.to_owned(), ::serde_json::json!(v)); })*
        map
    }};
    ($($k:literal => $v:expr),* $(,)?) => { json_fields!($($k => $v),*; ) };
}
macro_rules! json_map {
    ($($tt:tt)*) => { ::serde_json::Value::Object(json_fields!($($tt)*)) };
}
macro_rules! is_any {
    ($val:expr; $($pat:pat),+ $(,)?) => { matches!($val, $($pat)|+) };
}
macro_rules! decode_obj {
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* }) => { Ok::<_, String>($($ty)::+ { $($out)* }) };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } ..$rest:expr $(,)?) => { Ok::<_, String>($($ty)::+ { $($out)* ..$rest }) };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } = $field:ident $(, $($tail:tt)*)?) => {
        decode_obj!(@init $obj; $($ty)::+; { $($out)* $field, } $($($tail)*)?)
    };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } $field:ident = $expr:expr $(, $($tail:tt)*)?) => {
        decode_obj!(@init $obj; $($ty)::+; { $($out)* $field: $expr, } $($($tail)*)?)
    };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } $field:ident : $method:ident ($($arg:expr),+ $(,)?) $(, $($tail:tt)*)?) => {
        decode_obj!(@init $obj; $($ty)::+; { $($out)* $field: $obj.$method($($arg),+)?, } $($($tail)*)?)
    };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } $field:ident : $method:ident $(, $($tail:tt)*)?) => {
        decode_obj!(@init $obj; $($ty)::+; { $($out)* $field: $obj.$method(stringify!($field))?, } $($($tail)*)?)
    };
    ($obj:expr => $($ty:ident)::+ { $($body:tt)* }) => { decode_obj!(@init $obj; $($ty)::+; {} $($body)*) };
}
macro_rules! client_records {
    (@f [$(#[$m:meta])*] [$($d:path),*] $N:ident [$($out:tt)*]) => {
        $(#[$m])* #[derive(Debug, $($d,)*)] pub struct $N { $($out)* }
    };
    (@f $m:tt $d:tt $N:ident [$($out:tt)*] ?($lit:literal) $f:ident : $t:ty $(, $($r:tt)*)?) => {
        client_records!(@f $m $d $N [$($out)* #[cfg_attr(feature = "uniffi", uniffi(default = $lit))] pub $f: $t,] $($($r)*)?);
    };
    (@f $m:tt $d:tt $N:ident [$($out:tt)*] ? $f:ident : $t:ty $(, $($r:tt)*)?) => {
        client_records!(@f $m $d $N [$($out)* #[cfg_attr(feature = "uniffi", uniffi(default))] pub $f: $t,] $($($r)*)?);
    };
    (@f $m:tt $d:tt $N:ident [$($out:tt)*] $(#[$fm:meta])* $f:ident : $t:ty $(, $($r:tt)*)?) => {
        client_records!(@f $m $d $N [$($out)* $(#[$fm])* pub $f: $t,] $($($r)*)?);
    };
    (@one $(#[$m:meta])* [$($d:path),* $(,)?] uniffi($un:literal) $N:ident { $($body:tt)* }) => {
        client_records!(@f [$(#[$m])* #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = $un))]] [$($d),*] $N [] $($body)*);
    };
    (@one $(#[$m:meta])* [$($d:path),* $(,)?] uniffi $N:ident { $($body:tt)* }) => {
        client_records!(@f [$(#[$m])* #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]] [$($d),*] $N [] $($body)*);
    };
    (@one $(#[$m:meta])* [$($d:path),* $(,)?] $N:ident { $($body:tt)* }) => {
        client_records!(@f [$(#[$m])*] [$($d),*] $N [] $($body)*);
    };
    (@one $(#[$m:meta])* uniffi($un:literal) $N:ident { $($body:tt)* }) => {
        client_records!(@one $(#[$m])* [Clone, PartialEq, Eq, Hash] uniffi($un) $N { $($body)* });
    };
    (@one $(#[$m:meta])* uniffi $N:ident { $($body:tt)* }) => {
        client_records!(@one $(#[$m])* [Clone, PartialEq, Eq, Hash] uniffi $N { $($body)* });
    };
    (@one $(#[$m:meta])* $N:ident { $($body:tt)* }) => {
        client_records!(@one $(#[$m])* [Clone, PartialEq, Eq, Hash] $N { $($body)* });
    };
    ($( $(#[$m:meta])* $([$($d:path),* $(,)?])? $(uniffi $(($un:literal))?)? pub struct $N:ident { $($body:tt)* } )+) => {
        $(client_records!(@one $(#[$m])* $([$($d),*])? $(uniffi $(($un))?)? $N { $($body)* });)+
    };
}
macro_rules! decoders {
    ($( $v:vis fn $n:ident($o:ident, $ctx:expr) -> $($ty:ident)::+ { $($body:tt)* } )+) => {
        $($v fn $n(value: &::serde_json::Value) -> Result<$($ty)::+, String> {
            let $o = $crate::client::json::Obj::of(value, $ctx)?;
            decode_obj! { $o => $($ty)::+ { $($body)* } }
        })+
    };
}
macro_rules! client_methods {
    (@munch [$($out:tt)*]) => {
        impl<T: $crate::http::HttpTransport> $crate::client::ClientCore<T> { $($out)* }
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis dispatched $n:ident(&$this:ident $(, $($a:tt)*)?) -> $r:ty => $b:expr; $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v async fn $n(&$this $(, $($a)*)?) -> Result<$r, $crate::client::SessionError> { dispatched!($this, { $b }) }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis async fn $n:ident [$($g:tt)+] (&$this:ident $(, $($a:tt)*)?) -> $r:ty => $b:expr; $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v async fn $n<$($g)+>(&$this $(, $($a)*)?) -> Result<$r, $crate::client::SessionError> { $b }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis async fn $n:ident(&$this:ident $(, $($a:tt)*)?) -> raw $r:ty => $b:expr; $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v async fn $n(&$this $(, $($a)*)?) -> $r { $b }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis async fn $n:ident(&$this:ident $(, $($a:tt)*)?) -> $r:ty => $b:expr; $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v async fn $n(&$this $(, $($a)*)?) -> Result<$r, $crate::client::SessionError> { $b }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis get $n:ident(&$this:ident $(, $($a:tt)*)?) -> $r:ty => ($p:expr, $q:expr, $dec:expr $(,)?); $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v async fn $n(&$this $(, $($a)*)?) -> Result<$r, $crate::client::SessionError> { $this.get_decoded($p, $q, $dec).await }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis get_list $n:ident(&$this:ident $(, $($a:tt)*)?) -> $r:ty => ($p:expr, $q:expr, $k:expr, $dec:expr $(,)?); $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v async fn $n(&$this $(, $($a)*)?) -> Result<Vec<$r>, $crate::client::SessionError> { $this.get_list($p, $q, $k, $dec).await }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis delete $n:ident(&$this:ident $(, $($a:tt)*)?) => $p:expr; $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v async fn $n(&$this $(, $($a)*)?) -> Result<(), $crate::client::SessionError> { $this.delete($p).await }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis write_dec $n:ident(&$this:ident $(, $($a:tt)*)?) -> $r:ty => ($meth:expr, $p:expr, $body:expr, $dec:expr $(,)?); $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v async fn $n(&$this $(, $($a)*)?) -> Result<$r, $crate::client::SessionError> { $this.write_decoded($meth, $p, $body, $dec).await }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis write_ack $n:ident(&$this:ident $(, $($a:tt)*)?) -> $r:ty => ($meth:expr, $p:expr, $body:expr, $dec:expr $(,)?); $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v async fn $n(&$this $(, $($a)*)?) -> Result<$r, $crate::client::SessionError> { $this.write_acked($meth, $p, $body, $dec).await }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis const fn $n:ident($($a:tt)*) -> $r:ty => $b:expr; $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v const fn $n($($a)*) -> $r { $b }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis fn $n:ident [$($g:tt)+] ($($a:tt)*) -> $r:ty => $b:expr; $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v fn $n<$($g)+>($($a)*) -> $r { $b }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis fn $n:ident($($a:tt)*) -> $r:ty => $b:expr; $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v fn $n($($a)*) -> $r { $b }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* $v:vis fn $n:ident($($a:tt)*) => $b:expr; $($rest:tt)*) => {
        client_methods!(@munch [$($out)* $(#[$m])* $v fn $n($($a)*) { $b }] $($rest)*);
    };
    (@munch $($bad:tt)*) => { compile_error!("invalid client_methods! item"); };
    ($($item:tt)*) => { client_methods!(@munch [] $($item)*); };
}
macro_rules! impl_fns {
    (@m $(#[$m:meta])* $v:vis const fn $n:ident($($a:tt)*) -> $r:ty => $b:expr) => { $(#[$m])* $v const fn $n($($a)*) -> $r { $b } };
    (@m $(#[$m:meta])* $v:vis fn $n:ident($($a:tt)*) -> $r:ty => $b:expr) => { $(#[$m])* $v fn $n($($a)*) -> $r { $b } };
    (@m $(#[$m:meta])* $v:vis fn $n:ident($($a:tt)*) => $b:expr) => { $(#[$m])* $v fn $n($($a)*) { $b } };
    ($( $ty:ident $(<$($g:tt),+>)? { $( $(#[$m:meta])* $v:vis $(const $(@$c:tt)?)? fn $n:ident($($a:tt)*) $(-> $r:ty)? => $b:expr; )+ } )+) => {
        $(impl $(<$($g),+>)? $ty $(<$($g),+>)? { $( impl_fns!(@m $(#[$m])* $v $(const $($c)?)? fn $n($($a)*) $(-> $r)? => $b); )+ })+
    };
}
macro_rules! fns {
    () => {};
    ($(#[$m:meta])* $v:vis const fn $n:ident($($a:tt)*) -> $r:ty => $b:expr; $($rest:tt)*) => {
        $(#[$m])* $v const fn $n($($a)*) -> $r { $b } fns! { $($rest)* }
    };
    ($(#[$m:meta])* $v:vis fn $n:ident [$($g:tt)+] ($($a:tt)*) $(-> $r:ty)? => $b:expr; $($rest:tt)*) => {
        $(#[$m])* $v fn $n <$($g)+> ($($a)*) $(-> $r)? { $b } fns! { $($rest)* }
    };
    ($(#[$m:meta])* $v:vis fn $n:ident $(<$($g:ident $(: $b_ty:path)?),+>)? ($($a:tt)*) $(-> $r:ty)? => $b:expr; $($rest:tt)*) => {
        $(#[$m])* $v fn $n $(<$($g $(: $b_ty)?),+>)? ($($a)*) $(-> $r)? { $b } fns! { $($rest)* }
    };
    ($(#[$m:meta])* $v:vis fn $n:ident <$($lt:lifetime),+> ($($a:tt)*) $(-> $r:ty)? => $b:expr; $($rest:tt)*) => {
        $(#[$m])* $v fn $n <$($lt),+> ($($a)*) $(-> $r)? { $b } fns! { $($rest)* }
    };
}

pub mod agent_costs;
pub mod agent_info;
pub mod agent_tree;
mod attachment_previews;
pub mod automations;
pub mod branding;
pub mod browser;
pub mod browser_target;
pub mod comments;
pub mod configure;
pub mod create;
mod create_nested;
mod custom_agents;
pub mod databricks_session;
mod error;
pub mod events;
pub mod execution_logs;
mod export;
pub mod extension_reads;
mod external_send;
mod families;
pub mod fork;
pub mod gadgets;
pub mod harness_inventory;
mod harness_setup;
pub mod host_switch;
pub mod html_comments;
mod hydration;
pub mod import_review;
pub mod inbox;
pub mod inbox_items;
mod intent_lanes;
pub mod items;
mod journal;
pub(crate) mod json;
pub mod mcp_tools;
pub mod paired_workspace;
pub mod pdf_comments;
pub mod pending_pull_request_review;
pub mod pin_order;
pub mod policy_registry;
pub mod proactive_agent;
pub mod project_repository;
pub mod project_settings;
pub mod projects;
pub mod pull_request_detail;
pub mod pull_request_discovery;
pub mod pull_request_edits;
pub mod pull_request_lifecycle;
pub mod pull_request_publication;
pub mod pull_request_queue;
pub mod pull_requests;
mod recovery;
mod remote_browsers;
mod requests;
pub mod rewind;
mod routing;
mod sandbox;
mod sandbox_operations;
mod send_receipts;
pub mod server_admin;
mod session_actions;
pub mod session_mcp;
mod session_mcp_rows;
pub mod session_search;
pub mod session_tools;
pub mod sessions;
pub mod share;
pub mod sidebar_snapshot;
mod skills;
pub mod stream_log;
mod terminals;
pub mod usage;
pub mod user_settings;
mod workflows;
pub mod workspace_comparison;
mod workspace_connect;
pub mod workspace_file_link;
mod workspace_pull_request_images;
mod workspace_pull_request_writes;
mod workspace_pull_requests;

use std::collections::{BTreeMap, BTreeSet};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

pub use error::SessionError;
use events::ChangedFilesUpdate;
pub use routing::{SLICE_KEY_HEADER, SLICE_KEY_QUERY};
use sessions::SessionSummary;

use crate::attachments::{AttachmentDraftStore, DraftKey, FilesystemAttachments};
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::hosted::{ConnectedServer, HostedConnection};
use crate::auth::mode::ServerInfo;
use crate::discovery::{ServerDiscovery, discovery_from_response, manifest_request};
use crate::error::CoreError;
use crate::intents::{IntentLedger, IntentTimer};
use crate::ledger::SubmissionLedger;
use crate::server_url;

client_records! { [Clone, Copy, PartialEq, Eq] pub struct CoreConfig { allows_insecure_http: bool } }
client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum ClientEvent {
        ConnectionChanged { connected: bool },
        SessionsChanged { sessions: Vec<SessionSummary> },
        SessionsRemoved { ids: Vec<String> },
        InventoryInvalidated,
        HydrationRequested { session_id: String },
        ChangedFiles { session_id: String, environment_id: String, update: ChangedFilesUpdate },
        IntentTimerRequested { timer: IntentTimer },
        TurnExpected { session_id: String, expectation: u64 },
        TurnExpectationEnded { session_id: String, expectation: u64 },
    }
}
pub trait ClientListener: Send + Sync {
    fn on_event(&self, event: ClientEvent);
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct SubscriptionId(u64);
impl_fns! { SubscriptionId { #[must_use] pub const fn get(self) -> u64 => self.0; } }

#[derive(Debug, Default)]
struct State {
    connection: Option<HostedConnection>,
    connected: Option<ConnectedServer>,
    server_pages_reads: u64,
    info_read: std::sync::Weak<requests::InfoRead>,
    bearer_revision: u64,
    epoch: u64,
    summaries: BTreeMap<String, SessionSummary>,
    metadata_epochs: BTreeMap<String, u64>,
    removal_epochs: BTreeMap<String, u64>,
    metadata_revision: u64,
    revision: u64,
    live_sessions: BTreeSet<String>,
    awaiting_first_message: BTreeSet<String>,
    unlisted_creations: BTreeSet<String>,
    first_message_titles: BTreeMap<String, String>,
    configuration_mutations: BTreeSet<String>,
    changed_files: BTreeMap<(String, String), ChangedFilesFetch>,
    ledger: SubmissionLedger,
    send_receipts: BTreeMap<DraftKey, send_receipts::SendReceipt>,
    intents: IntentLedger,
    link_watched: bool,
    link_down: bool,
    link_returns: u64,
    drafts: AttachmentDraftStore,
    attachment_policy: FilesystemAttachments,
    composer: BTreeMap<(String, String), String>,
    turn_expectations: u64,
    events: Vec<ClientEvent>,
    routing: routing::ReplicaRouting,
    side_chats: BTreeSet<String>,
    stream_logs: BTreeMap<String, stream_log::StreamLog>,
    background_titles_off: bool,
    workspace_pull_requests: workspace_pull_requests::PageRoutes,
}
#[derive(Debug, Default, Clone, Copy)]
struct ChangedFilesFetch {
    epoch: u64,
    in_flight: bool,
}
impl_fns! {
    State {
        fn reset_connection_state(&mut self) => {
            self.epoch = self.epoch.wrapping_add(1);
            (self.connected, self.info_read, self.link_watched, self.link_down) = (None, std::sync::Weak::new(), false, false);
            self.summaries.clear(); self.metadata_epochs.clear(); self.removal_epochs.clear();
            self.configuration_mutations.clear(); self.changed_files.clear();
            self.workspace_pull_requests = workspace_pull_requests::PageRoutes::default();
            self.live_sessions.clear(); self.awaiting_first_message.clear(); self.unlisted_creations.clear();
            self.first_message_titles.clear(); self.routing = routing::ReplicaRouting::default();
            self.side_chats.clear(); self.attachment_policy = FilesystemAttachments::default();
        };
        fn end_turn_expectation(&mut self, session_id: &str, expectation: u64) =>
            self.events.push(ClientEvent::TurnExpectationEnded { session_id: session_id.to_owned(), expectation });
        fn take_events(&mut self) -> Vec<ClientEvent> => {
            let mut events = std::mem::take(&mut self.events);
            if self.side_chats.is_empty() && self.intents.is_empty() { return events; }
            for event in &mut events {
                if let ClientEvent::SessionsChanged { sessions } = event {
                    sessions.retain(|s| !self.side_chats.contains(&s.id));
                    *sessions = self.shown_rows(std::mem::take(sessions));
                }
            }
            events.retain(|e| !matches!(e, ClientEvent::SessionsChanged { sessions } if sessions.is_empty()));
            events
        };
        fn routes_by_host(&self) -> bool => self.connection.as_ref().is_some_and(|c| c.endpoint().routes_by_host());
        fn is_connected(&self) -> bool => self.connection.as_ref().is_some_and(HostedConnection::is_connected);
        fn metadata_epoch(&self, id: &str) -> u64 => self.metadata_epochs.get(id).copied().unwrap_or(0);
        fn bump_metadata_epoch(&mut self, id: &str) => {
            let epoch = self.metadata_epochs.entry(id.to_owned()).or_insert(0);
            *epoch = epoch.wrapping_add(1);
        };
        fn remove_summary(&mut self, id: &str) => {
            self.bump_metadata_epoch(id);
            self.removal_epochs.insert(id.to_owned(), self.metadata_epoch(id));
            self.summaries.remove(id);
            self.drop_intents(id);
        };
        fn record_summary(&mut self, mut summary: SessionSummary) -> SessionSummary => {
            if let Some(title) = self.first_message_titles.get(&summary.id) {
                if summary.title == crate::reconcile::UNTITLED_SESSION { summary.title.clone_from(title); }
                else if summary.title != *title { self.first_message_titles.remove(&summary.id); }
            }
            let changed = self.summaries.get(&summary.id).is_none_or(|p| {
                p.configuration != summary.configuration || p.status != summary.status || p.is_read_only != summary.is_read_only || p.is_archived != summary.is_archived
            });
            if changed { self.bump_metadata_epoch(&summary.id); }
            self.metadata_revision = self.metadata_revision.wrapping_add(1);
            summary.configuration_revision = Some(self.metadata_revision);
            summary
        };
        fn cache_summary(&mut self, summary: &SessionSummary) => { self.summaries.insert(summary.id.clone(), summary.clone()); };
        pub(super) fn record_created_session(&mut self, id: String, decoded: Option<sessions::DecodedSnapshot>, awaiting_first_message: bool) -> crate::creation::CreationReceipt => {
            let summary = decoded.and_then(|d| { let e = self.metadata_epoch(&id); self.accept_projection(&d.projection, e).ok() });
            if let Some(summary) = &summary { self.events.push(ClientEvent::SessionsChanged { sessions: vec![summary.clone()] }); }
            self.events.push(ClientEvent::InventoryInvalidated);
            if awaiting_first_message { self.awaiting_first_message.insert(id.clone()); }
            self.unlisted_creations.insert(id.clone());
            crate::creation::CreationReceipt { session_id: id, summary }
        };
        fn scope(&self) -> Result<String, SessionError> => self.scope_id().ok_or(SessionError::NotConnected);
        fn scope_id(&self) -> Option<String> => self.connected.as_ref().map(|s| s.scope.account_id());
        fn authentication_failed(&mut self) => {
            if let Some(connection) = self.connection.as_mut() { connection.disconnect(); }
            self.reset_connection_state();
            self.events.push(ClientEvent::ConnectionChanged { connected: false });
        };
    }
}
#[derive(Debug)]
pub struct ClientCore<T> {
    transport: T,
    config: CoreConfig,
    submission_seed: Option<u64>,
    state: Mutex<State>,
    listeners: Mutex<Listeners>,
    timezone: Mutex<Option<String>>,
    native_browser_relay: Mutex<Option<bool>>,
}
const TIMEZONE_HEADER: &str = "X-Omnigent-Timezone";
#[derive(Default)]
struct Listeners {
    next_id: u64,
    entries: Vec<(SubscriptionId, Arc<dyn ClientListener>)>,
}
impl std::fmt::Debug for Listeners {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Listeners")
            .field("next_id", &self.next_id)
            .field("count", &self.entries.len())
            .finish()
    }
}
fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}
client_methods! {
    pub fn new(transport: T, config: CoreConfig) -> Self => Self {
        transport, config, submission_seed: None, state: Mutex::new(State::default()),
        listeners: Mutex::new(Listeners::default()), timezone: Mutex::new(None), native_browser_relay: Mutex::new(None),
    };
    #[must_use] pub const fn with_submission_seed(mut self, seed: u64) -> Self => { self.submission_seed = Some(seed); self };
    pub const fn config(&self) -> CoreConfig => self.config;
    pub fn set_timezone(&self, timezone: Option<&str>) => {
        let valid = timezone.filter(|z| !z.is_empty() && z.len() <= 64 && z.bytes().all(|b| b.is_ascii_alphanumeric() || b"/_+-".contains(&b)));
        *lock(&self.timezone) = valid.map(str::to_owned);
    };
    pub fn timezone(&self) -> Option<String> => lock(&self.timezone).clone();
    pub const fn transport(&self) -> &T => &self.transport;
    pub async fn discover_server(&self, server_url: &str) -> raw Result<ServerDiscovery, CoreError> => {
        let url = server_url::normalize(server_url, self.config.allows_insecure_http)
            .map_err(|e| CoreError::InvalidUrl { message: e.to_string() })?;
        discovery_from_response(&url, &self.transport.send(manifest_request(&url)).await?)
    };
    pub fn subscribe(&self, listener: Arc<dyn ClientListener>) -> SubscriptionId => {
        let mut listeners = lock(&self.listeners);
        let id = SubscriptionId(listeners.next_id);
        listeners.next_id = listeners.next_id.wrapping_add(1);
        listeners.entries.push((id, listener));
        id
    };
    pub fn unsubscribe(&self, id: SubscriptionId) -> bool => {
        let mut listeners = lock(&self.listeners);
        let before = listeners.entries.len();
        listeners.entries.retain(|(entry, _)| *entry != id);
        listeners.entries.len() != before
    };
    pub fn listener_count(&self) -> usize => lock(&self.listeners).entries.len();
    fn dispatch(&self) => {
        let events = lock(&self.state).take_events();
        if events.is_empty() { return; }
        let listeners: Vec<_> = lock(&self.listeners).entries.iter().map(|(_, l)| Arc::clone(l)).collect();
        for event in events { for listener in &listeners { listener.on_event(event.clone()); } }
    };
    pub async fn connect(&self, endpoint: ServerEndpoint, bearer: Option<SecretString>, expected_user_id: Option<String>) -> ConnectedServer =>
        self.connect_knowing(endpoint, bearer, expected_user_id, None).await;
    pub async fn connect_knowing(&self, endpoint: ServerEndpoint, bearer: Option<SecretString>, expected_user_id: Option<String>, info: Option<ServerInfo>) -> ConnectedServer => {
        let connection = HostedConnection::new(endpoint, bearer, expected_user_id)?;
        dispatch!(self, self.run_connect(connection, info).await)
    };
    pub async fn reconnect(&self) -> ConnectedServer => {
        let connection = lock(&self.state).connection.take().ok_or(SessionError::NotConnected)?;
        dispatch!(self, self.run_connect(connection, None).await)
    };
    async fn run_connect(&self, mut connection: HostedConnection, info: Option<ServerInfo>) -> ConnectedServer => {
        let epoch = {
            let mut state = lock(&self.state);
            let was_connected = state.is_connected();
            state.connection = None;
            state.reset_connection_state();
            if was_connected { state.events.push(ClientEvent::ConnectionChanged { connected: false }); }
            state.epoch
        };
        let result = connection.connect_knowing(&self.transport, info).await;
        let mut state = lock(&self.state);
        if state.epoch != epoch { return Err(SessionError::NotConnected); }
        state.connection = Some(connection);
        let server = result?;
        state.connected = Some(server.clone());
        state.events.push(ClientEvent::ConnectionChanged { connected: true });
        Ok(server)
    };
    pub fn disconnect(&self) => {
        {
            let mut state = lock(&self.state);
            let was_connected = state.is_connected();
            if let Some(c) = state.connection.as_mut() { c.disconnect(); }
            state.reset_connection_state();
            if was_connected { state.events.push(ClientEvent::ConnectionChanged { connected: false }); }
        }
        self.dispatch();
    };
    pub fn rotate_bearer(&self, bearer: SecretString) -> Result<(), SessionError> => {
        let mut state = lock(&self.state);
        let connection = state.connection.as_mut().filter(|c| c.is_connected()).ok_or(SessionError::NotConnected)?;
        connection.rotate_bearer(bearer)?;
        state.bearer_revision = state.bearer_revision.wrapping_add(1);
        state.info_read = std::sync::Weak::new();
        Ok(())
    };
    pub fn is_connected(&self) -> bool => lock(&self.state).is_connected();
    pub fn connected_server(&self) -> Option<ConnectedServer> => lock(&self.state).connected.clone();
    pub fn attachment_policy(&self) -> FilesystemAttachments => lock(&self.state).attachment_policy.clone();
    pub(crate) fn record_attachment_policy(&self, info: &serde_json::Value) => lock(&self.state).attachment_policy = FilesystemAttachments::from_info(info);
    pub fn cached_summary(&self, session_id: &str) -> Option<SessionSummary> => lock(&self.state).summaries.get(session_id).cloned();
    pub fn shown_summaries(&self, ids: &[String]) -> Vec<SessionSummary> => {
        let state = lock(&self.state);
        let rows = ids.iter().filter_map(|id| state.summaries.get(id).cloned()).collect();
        state.shown_rows(rows)
    };
    pub fn cached_summaries(&self) -> Vec<SessionSummary> => lock(&self.state).summaries.values().cloned().collect();
    pub fn set_live_session(&self, session_id: &str, live: bool) => {
        let mut state = lock(&self.state);
        if live { state.live_sessions.insert(session_id.to_owned()); } else { state.live_sessions.remove(session_id); }
    };
    pub fn clear_live_sessions(&self) => lock(&self.state).live_sessions.clear();
    pub fn is_live_session(&self, session_id: &str) -> bool => lock(&self.state).live_sessions.contains(session_id);
}

#[cfg(test)]
use crate::http::HttpTransport;
#[cfg(test)]
pub(crate) mod test_support;
macro_rules! test_mods { ($($m:ident),+ $(,)?) => { $(#[cfg(test)] mod $m;)+ }; }
test_mods! {
    discovery_tests, helpers_tests, client_tests, create_tests, configure_tests, fork_tests,
    routing_tests, skills_tests, queue_tests, external_send_tests, export_tests,
    attachment_previews_tests, recovery_tests, sandbox_operations_tests, agent_info_tests,
    pull_requests_tests, workspace_comparison_tests, workspace_pull_requests_tests,
    pull_request_detail_tests, mcp_tools_tests, journal_tests
}
