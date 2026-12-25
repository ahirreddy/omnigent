//! Bridge messages: validation, host responses, and manifest permission-to-method mapping.

#![allow(
    clippy::redundant_pub_crate,
    reason = "crate-internal helpers of a private module; `pub` would trip rustc's unreachable_pub"
)]

use std::collections::BTreeSet;

use serde_json::{Map, Value, json};

use super::{
    EXTENSION_RPC_SOURCE, ExtensionIdentity, MAX_ERROR_CHARS, MAX_EXTENSION_MESSAGE_BYTES, bounded,
};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, table};

pub_consts! {
    const MAX_MESSAGE_NODES: usize = 5_000;
    const MAX_SESSION_PAGE_BYTES: usize = 512 * 1024;
    const MAX_SESSION_PAGE_NODES: usize = 25_000;
    const MAX_DEPTH: usize = 20;
    const MAX_OBJECT_ENTRIES: usize = 256;
    const SCALAR_BYTES: usize = 8;
    const HOST_METHODS: [(&str, Option<&str>); 14] = table! {
        ("navigation.openPage", Some("navigation")), ("navigation.openSession", Some("navigation")),
        ("navigation.openNewSession", Some("navigation")), ("navigation.openExternal", Some("navigation")),
        ("theme.getCurrent", None), ("theme.subscribe", None),
        ("storage.user.get", Some("storage.user")), ("storage.user.set", Some("storage.user")),
        ("storage.user.delete", Some("storage.user")), ("sessions.getCached", Some("sessions.read")),
        ("sessions.listPage", Some("sessions.read")), ("sessions.pullRequest", Some("sessions.read")),
        ("projects.list", Some("projects.read")), ("projects.create", Some("projects.write"))
    };
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq)] pub enum ExtensionInbound {
        Ready, Incompatible { sdk_api_version: f64 }, Failed { message: String },
        Request { request_id: String, method: String, params: Option<Value> },
        Cancel { request_id: String },
    }
}

struct Budget {
    bytes: usize,
    nodes: usize,
}

impl Budget {
    methods! {
        const fn spend(&mut self, bytes: usize) -> bool {
            lut! { self.bytes.checked_sub(bytes); Some(left) => { self.bytes = left; true }; None => false; }
        }
        const fn node(&mut self, depth: usize) -> bool {
            lut! { self.nodes.checked_sub(1); Some(left) if depth <= MAX_DEPTH => { self.nodes = left; true }; _ => false; }
        }
        fn visit(&mut self, value: &Value, depth: usize) -> bool {
            if !self.node(depth) { return false; }
            lut! { value;
                Value::Null | Value::Bool(_) | Value::Number(_) => self.spend(SCALAR_BYTES);
                Value::String(text) => self.text(text);
                Value::Array(items) => items.iter().all(|i| self.visit(i, depth + 1));
                Value::Object(entries) => entries.len() <= MAX_OBJECT_ENTRIES && entries.iter().all(|(k, i)| self.node(depth + 1) && self.text(k) && self.visit(i, depth + 1));
            }
        }
        fn text(&mut self, text: &str) -> bool { self.spend(text.encode_utf16().count().saturating_mul(2)) }
    }
}

methods! {
    #[must_use] pub fn host_method_permission(method: &str) -> Option<Option<&'static str>> => "Permission needed by a host method." {
        HOST_METHODS.iter().find(|(n, _)| *n == method).map(|(_, p)| *p)
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "extension_granted_methods"))] pub fn granted_host_methods(permissions: &[String]) -> Vec<String> => "Sorted host methods granted by `permissions`." {
        let mut granted: Vec<_> = HOST_METHODS.iter()
            .filter(|(_, p)| p.is_none_or(|need| permissions.iter().any(|h| h == need)))
            .map(|(n, _)| (*n).to_owned()).collect();
        granted.sort();
        granted
    }
    #[must_use] pub fn parse_inbound(text: &str, identity: &ExtensionIdentity) -> Option<ExtensionInbound> => "Well-formed inbound bridge message within budget." {
        let value: Value = serde_json::from_str(text).ok()?;
        let msg = value.as_object()?;
        if !matches_identity(msg, identity) || !within_budget(&value, false) { return None; }
        let field = |k: &str| msg.get(k).and_then(Value::as_str).map(str::to_owned);
        lut! { msg.get("type").and_then(Value::as_str)?;
            "ready" => Some(ExtensionInbound::Ready);
            "incompatible" => Some(ExtensionInbound::Incompatible { sdk_api_version: msg.get("sdkApiVersion")?.as_f64()? });
            "error" => Some(ExtensionInbound::Failed { message: bounded(&field("message")?, MAX_ERROR_CHARS) });
            "cancel" => Some(ExtensionInbound::Cancel { request_id: field("requestId")? });
            "request" => Some(build! { ExtensionInbound::Request { request_id: field("requestId")?, method: field("method")?, params: msg.get("params").cloned() } });
            _ => None;
        }
    }
    fn matches_identity(msg: &Map<String, Value>, id: &ExtensionIdentity) -> bool {
        let t = |k: &str| msg.get(k).and_then(Value::as_str);
        t("source") == Some(EXTENSION_RPC_SOURCE) && t("extensionId") == Some(id.extension_id.as_str())
            && t("pageId") == Some(id.page_id.as_str()) && t("view") == Some(id.view.as_str())
            && t("nonce") == Some(id.nonce.as_str()) && msg.get("apiVersion").and_then(Value::as_f64) == Some(f64::from(id.api_version))
    }
    pub(crate) fn within_budget(value: &Value, session_page: bool) -> bool {
        let (bytes, nodes) = choose! { session_page => (MAX_SESSION_PAGE_BYTES, MAX_SESSION_PAGE_NODES); (MAX_EXTENSION_MESSAGE_BYTES, MAX_MESSAGE_NODES) };
        build! { Budget { bytes, nodes } }.visit(value, 0)
    }
    fn envelope(id: &ExtensionIdentity, kind: &str) -> Map<String, Value> {
        Map::from_iter([
            ("extensionId".into(), json!(id.extension_id)), ("pageId".into(), json!(id.page_id)),
            ("view".into(), json!(id.view)), ("nonce".into(), json!(id.nonce)),
            ("apiVersion".into(), json!(id.api_version)), ("source".into(), json!(EXTENSION_RPC_SOURCE)),
            ("type".into(), json!(kind)),
        ])
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "extension_init_message"))] pub fn init_message(identity: &ExtensionIdentity, capabilities: &[String]) -> String => "`init` naming host methods the page may call." {
        let mut msg = envelope(identity, "init");
        msg.insert("capabilities".into(), json!(capabilities.iter().collect::<BTreeSet<_>>()));
        Value::Object(msg).to_string()
    }
    #[must_use] pub fn response_message(identity: &ExtensionIdentity, request_id: &str, method: &str, result: &Value) -> String => "Answer to `request_id`, or `ResponseTooLarge`." {
        if !within_budget(result, matches!(method, "sessions.listPage" | "sessions.getCached")) {
            return error_response_message(identity, request_id, "ResponseTooLarge", "Host response exceeds the limit");
        }
        let mut msg = envelope(identity, "response");
        msg.insert("requestId".into(), json!(request_id));
        msg.insert("result".into(), result.clone());
        Value::Object(msg).to_string()
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "extension_error_message"))] pub fn error_response_message(identity: &ExtensionIdentity, request_id: &str, code: &str, message: &str) -> String => "Failed answer to `request_id`." {
        let mut resp = envelope(identity, "response");
        resp.insert("requestId".into(), json!(request_id));
        resp.insert("error".into(), json!({"code": code, "message": bounded(message, MAX_ERROR_CHARS)}));
        Value::Object(resp).to_string()
    }
    #[must_use] pub fn event_message(identity: &ExtensionIdentity, event: &str, value: &Value) -> Option<String> => "Event for subscribers; `None` if over budget." {
        let mut msg = envelope(identity, "event");
        msg.insert("event".into(), json!(event));
        msg.insert("value".into(), value.clone());
        let msg = Value::Object(msg);
        within_budget(&msg, false).then(|| msg.to_string())
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "extension_dispose_message"))] pub fn dispose_message(identity: &ExtensionIdentity) -> String => "`dispose`: page going away." {
        Value::Object(envelope(identity, "dispose")).to_string()
    }
}
