//! Runner ⇄ host connection messages (design doc section 5.7).

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::messages::{AttachMode, CreatedBy, Owner};
use crate::wire_enum::{pub_enums, pub_structs};

pub_enums! {
    /// The first frame of a host socket connection.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    #[serde(tag = "type", rename_all = "snake_case")]
    pub enum Preamble {
        Attach {
            protocol: u32 => "Protocol major.",
            tab_id: String => "The tab.",
            mode: AttachMode => "The mode the server authorized.",
        } => "A media attach; the client protocol follows.",
        Control => "Control requests and responses follow.",
    }
}

pub_structs! {
    /// A control request.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct ControlRequest {
        #[serde(rename = "type")] pub message_type: String => "Always `request`.",
        pub id: String => "Correlates the response.",
        pub op: String => "The operation, for example `tabs.create`.",
        pub args: Value => "Its arguments.",
    }
    /// A control error.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct ControlError {
        pub code: String => "`not_found`, `invalid_input`, `unavailable` or `internal`.",
        pub message: String => "Detail.",
    }
    /// A control response.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct ControlResponse {
        #[serde(rename = "type")] pub message_type: String => "Always `response`.",
        pub id: String => "The request's id.",
        pub ok: bool => "Success.",
        #[serde(default, skip_serializing_if = "Option::is_none")] pub result: Option<Value> => "The result, when `ok`.",
        #[serde(default, skip_serializing_if = "Option::is_none")] pub error: Option<ControlError> => "The error, when not `ok`.",
    }
    /// A host tab.
    #[allow(clippy::struct_excessive_bools, reason = "independent facts of the wire record, mirrored one to one")]
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct TabRecord {
        pub id: String => "Tab id.",
        pub session_id: String => "Owning session.",
        pub url: String => "URL.",
        pub title: String => "Title.",
        pub loading: bool => "Loading.",
        pub owner: Owner => "Owner.",
        pub needs_attention: bool => "A handoff is pending.",
        pub profile: String => "Profile.",
        pub created_by: CreatedBy => "Creator.",
        pub target_id: String => "CDP target id.",
        pub can_go_back: bool => "History back possible.",
        pub can_go_forward: bool => "History forward possible.",
    }
    /// The encoder a host runs.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct EncoderInfo {
        pub path: String => "Executable path.",
        pub kind: String => "`x264` or `ffmpeg`.",
    }
    /// `host.json`.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct HostInfo {
        pub pid: u32 => "Process id.",
        pub socket: String => "Socket path.",
        pub cdp_port: u16 => "Loopback CDP port.",
        pub version: String => "Host version.",
        pub profile: String => "Profile.",
        pub started_at: String => "RFC 3339 UTC start time.",
        pub encoder: EncoderInfo => "The encoder.",
    }
}
