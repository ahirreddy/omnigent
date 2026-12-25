//! Runner ⇄ host connection messages.

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::messages::{AttachMode, CreatedBy, Owner};
use crate::wire_enum::{eq_structs, pub_structs};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Preamble {
    Attach {
        protocol: u32,
        tab_id: String,
        mode: AttachMode,
    },
    Control,
}

eq_structs! {
    pub struct ControlResponse {
        #[serde(rename = "type")] message_type: String,
        req { id: String, ok: bool },
        opt { result: Value, error: ControlError },
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct ControlRequest {
        #[serde(rename = "type")] message_type: String, id: String, op: String, args: Value,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct ControlError { code: String, message: String }
    #[allow(clippy::struct_excessive_bools, reason = "independent facts of the wire record, mirrored one to one")]
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct TabRecord {
        id: String, session_id: String, url: String, title: String, loading: bool, owner: Owner,
        needs_attention: bool, profile: String, created_by: CreatedBy, target_id: String,
        can_go_back: bool, can_go_forward: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct EncoderInfo { path: String, kind: String }
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct HostInfo {
        pid: u32, socket: String, cdp_port: u16, version: String, profile: String,
        started_at: String, encoder: EncoderInfo,
    }
}
