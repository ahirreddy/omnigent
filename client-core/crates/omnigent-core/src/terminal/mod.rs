//! Session terminals: lifecycle requests, the attach stream codec, and the attach state machine.

pub mod attach;
pub mod codec;
pub mod inventory;
pub mod resource;
pub mod rest;
pub mod session;

#[cfg(test)]
mod fixture_tests;

pub use attach::{
    AttachConfig, AttachFailure, AttachInput, AttachOutput, AttachState, ClosedReason, DropReason,
    TerminalAttach, is_transport_close,
};
pub use codec::{ClientFrame, FrameError, GridSize, MAX_CLIPBOARD_BYTES, ServerFrame};
pub use inventory::{
    ACTIVITY_WINDOW_MS, InventoryError, TerminalInventory, TerminalRow, TerminalStatus,
};
pub use resource::{AGENT_TERMINAL_IDS, TerminalPage, TerminalResource};
pub use rest::{
    AttachOptions, CreateTerminal, DeleteOutcome, ListOrder, ListTerminals, ShellActivity,
    TerminalEndpoint, TerminalError, delete_response, list_response, resource_response,
    shell_activity_response, user_session_key,
};
pub use session::{
    HarnessTerminal, OWNER_LEVEL, TERMINAL_UI_LABEL, TERMINAL_UI_VALUE, attach_options, can_type,
    is_terminal_first,
};
