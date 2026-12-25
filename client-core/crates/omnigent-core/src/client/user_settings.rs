//! The caller's own server-side settings (`/v1/settings`).

use serde_json::{Value, json};

use super::json::Obj;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

const TITLE_INSTRUCTIONS_PATH: &str = "/v1/settings/session-title-instructions";

/// The server's limit until its first answer reports one.
pub const DEFAULT_TITLE_INSTRUCTIONS_MAX_CHARS: u64 = 4000;

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "SessionTitleInstructionsRecord"))] pub struct SessionTitleInstructions => "Caller's session title instructions and server max length." {
        pub instructions: Option<String>, pub max_chars: u64,
    }
}

impl SessionTitleInstructions {
    /// Decodes a `GET` or `PUT` answer.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let obj = Obj::of(value, TITLE_INSTRUCTIONS_PATH)?;
        decode_obj! { obj => Self {
            instructions: non_empty,
            max_chars = obj.opt_u64("max_chars")?.unwrap_or(DEFAULT_TITLE_INSTRUCTIONS_MAX_CHARS),
        }}
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// The caller's title instructions (`GET /v1/settings/session-title-instructions`).
    pub async fn session_title_instructions(
        &self,
    ) -> Result<SessionTitleInstructions, SessionError> {
        self.get_decoded(
            TITLE_INSTRUCTIONS_PATH,
            &[],
            SessionTitleInstructions::from_value,
        )
        .await
    }

    /// Saves the caller's title instructions, trimmed; blank or `None` clears them (`PUT /v1/settings/session-title-instructions`).
    pub async fn save_session_title_instructions(
        &self,
        instructions: Option<&str>,
    ) -> Result<SessionTitleInstructions, SessionError> {
        let trimmed = instructions.map(str::trim).filter(|text| !text.is_empty());
        self.write_acked(
            "PUT",
            TITLE_INSTRUCTIONS_PATH,
            &json!({ "instructions": trimmed }),
            SessionTitleInstructions::from_value,
        )
        .await
    }
}

#[cfg(test)]
#[path = "user_settings_tests.rs"]
mod tests;
