//! The caller's own server-side settings (`/v1/settings`).

use serde_json::{Value, json};

use super::json::Obj;

const TITLE_INSTRUCTIONS_PATH: &str = "/v1/settings/session-title-instructions";
pub const DEFAULT_TITLE_INSTRUCTIONS_MAX_CHARS: u64 = 4000;

client_records! {
    uniffi("SessionTitleInstructionsRecord") pub struct SessionTitleInstructions {
        instructions: Option<String>, max_chars: u64,
    }
}

impl_fns! {
    SessionTitleInstructions {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, TITLE_INSTRUCTIONS_PATH)?;
            decode_obj! { obj => Self {
                instructions: non_empty,
                max_chars = obj.opt_u64("max_chars")?.unwrap_or(DEFAULT_TITLE_INSTRUCTIONS_MAX_CHARS),
            }}
        };
    }
}

client_methods! {
    pub get session_title_instructions(&self) -> SessionTitleInstructions => (TITLE_INSTRUCTIONS_PATH, &[], SessionTitleInstructions::from_value);
    pub write_ack save_session_title_instructions(&self, instructions: Option<&str>) -> SessionTitleInstructions => (
        "PUT", TITLE_INSTRUCTIONS_PATH, &json!({ "instructions": instructions.map(str::trim).filter(|t| !t.is_empty()) }), SessionTitleInstructions::from_value
    );
}

#[cfg(test)]
#[path = "user_settings_tests.rs"]
mod tests;
