//! The server operator's branding (`/v1/info.branding`, `GET /v1/branding/logo/{variant}`).

use serde_json::Value;

use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

const LOGO_PREFIX: &str = "/v1/branding/logo/";
/// The largest logo the server serves.
pub const MAX_LOGO_BYTES: usize = 5 * 1024 * 1024;

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "ServerBranding"))] pub struct Branding => "The operator's branding, when it sets any." {
        pub app_name: Option<String> => "Replaces \"Omnigent\" where the app names itself.",
        pub heading: Option<String> => "Replaces the new-session heading; `Some(\"\")` hides it.",
        pub logo_main: Option<String> => "The main logo's path, shown in place of the mascot.",
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub logo_loading: Option<String> => "The working indicator's logo path.",
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub logo_favicon: Option<String> => "The favicon's path.",
        pub powered_by: bool => "\"Powered by Omnigent\" shows.",
    }
}

impl Branding {
    /// The branding in a `/v1/info` body, or `None` when it sets nothing (or is missing).
    #[must_use]
    pub fn from_info(info: &Value) -> Option<Self> {
        let branding = info.get("branding")?.as_object()?;
        let text = |value: Option<&Value>| {
            value
                .and_then(Value::as_str)
                .filter(|text| !text.trim().is_empty())
                .map(str::to_owned)
        };
        let logos = branding.get("logos").and_then(Value::as_object);
        let logo = |variant: &str| {
            text(logos.and_then(|logos| logos.get(variant)))
                .filter(|path| path.starts_with(LOGO_PREFIX))
        };
        let parsed = Self {
            app_name: text(branding.get("app_name")),
            heading: branding
                .get("heading")
                .and_then(Value::as_str)
                .map(str::to_owned),
            logo_main: logo("main"),
            logo_loading: logo("loading"),
            logo_favicon: logo("favicon"),
            powered_by: branding.get("powered_by").and_then(Value::as_bool) != Some(false),
        };
        let unset = Self {
            powered_by: true,
            ..Self::default()
        };
        (parsed != unset).then_some(parsed)
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// A branding logo's bytes, by the path `/v1/info.branding.logos` gave.
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] for a path outside the logo route, [`SessionError::MalformedResponse`] for an empty or oversized image, and the read errors.
    pub async fn branding_logo(&self, path: &str) -> Result<Vec<u8>, SessionError> {
        dispatched!(self, {
            let variant = path
                .strip_prefix(LOGO_PREFIX)
                .filter(|variant| {
                    !variant.is_empty() && variant.bytes().all(|byte| byte.is_ascii_lowercase())
                })
                .ok_or_else(|| SessionError::InvalidIdentifier {
                    value: path.to_owned(),
                })?;
            let response = self
                .read(self.prepare("GET", &format!("{LOGO_PREFIX}{variant}"), &[], None)?)
                .await?;
            if response.body.is_empty() || response.body.len() > MAX_LOGO_BYTES {
                return Err(SessionError::MalformedResponse {
                    detail: format!("{path}: {} bytes is not a logo", response.body.len()),
                });
            }
            Ok(response.body)
        })
    }
}

#[cfg(test)]
#[path = "branding_tests.rs"]
mod tests;
