//! The caller's own server-side settings (`/v1/settings`).

use serde_json::{Value, json};

use super::json::{as_object, opt_str_non_empty, opt_u64};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

const TITLE_INSTRUCTIONS_PATH: &str = "/v1/settings/session-title-instructions";

/// The server's limit until its first answer reports one.
pub const DEFAULT_TITLE_INSTRUCTIONS_MAX_CHARS: u64 = 4000;

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "SessionTitleInstructionsRecord"))] pub struct SessionTitleInstructions => "The caller's saved title instructions and the limit the server enforces." {
        pub instructions: Option<String> => "Saved guidance; `None` when only the server's or the default title prompt applies.",
        pub max_chars: u64 => "The longest guidance the server accepts, in characters (code points).",
    }
}

impl SessionTitleInstructions {
    /// Decodes a `GET` or `PUT` answer.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, TITLE_INSTRUCTIONS_PATH)?;
        Ok(Self {
            instructions: opt_str_non_empty(object, "instructions")?,
            max_chars: opt_u64(object, "max_chars")?
                .unwrap_or(DEFAULT_TITLE_INSTRUCTIONS_MAX_CHARS),
        })
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// The caller's title instructions (`GET /v1/settings/session-title-instructions`).
    /// # Errors
    /// The read errors; [`SessionError::MalformedResponse`].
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
    /// # Errors
    /// `Rejected` (400) for guidance over the server's limit; the write errors; `DeliveryUncertain` for an unreadable acknowledgement.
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
