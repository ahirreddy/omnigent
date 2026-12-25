//! Reads for extension pages: the installed extensions (`GET /v1/extensions`), their bundle assets, and the session list pages the `sessions.listPage` host method answers with.

use serde_json::Value;

use super::requests::{error_code, invalid_input, malformed};
use super::{ClientCore, SessionError};
use crate::extensions::{
    Extension, ExtensionHostError, SessionPageRequest, SessionRows, asset_path, decode_catalog,
    decode_session_rows,
};
use crate::http::HttpTransport;
use crate::macros::pub_enums;

const CATALOG_PATH: &str = "/v1/extensions";
const SESSIONS_PATH: &str = "/v1/sessions";

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ExtensionAsset => "A bundle asset as read." {
        Loaded { text: String => "The text." } => "The asset's text.",
        Stale => "The server no longer has this digest (it restarted with another build): read the catalog again for the current one.",
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// The enabled extensions.
    /// # Errors
    /// The read errors and [`SessionError::MalformedResponse`].
    pub async fn extensions(&self) -> Result<Vec<Extension>, SessionError> {
        let result = self.get_json(CATALOG_PATH, &[]).await;
        self.dispatch();
        match result {
            Ok(value) => decode_catalog(&value).map_err(malformed(CATALOG_PATH)),
            Err(SessionError::HttpStatus { status: 404 }) => Ok(Vec::new()),
            Err(error) => Err(error),
        }
    }

    /// Reads the asset at `url`, one of extension `extension_id`'s bundle assets.
    /// # Errors
    /// [`SessionError::InvalidInput`] for a URL that is not one of the extension's assets; the read errors; [`SessionError::MalformedResponse`] for text that is not UTF-8.
    pub async fn extension_asset(
        &self,
        extension_id: &str,
        url: &str,
    ) -> Result<ExtensionAsset, SessionError> {
        let path = asset_path(url, extension_id)
            .ok_or_else(|| invalid_input("not one of the extension's assets"))?;
        let result = self.read(self.prepare("GET", path, &[], None)?).await;
        self.dispatch();
        match result {
            Ok(response) => String::from_utf8(response.body)
                .map(|text| ExtensionAsset::Loaded { text })
                .map_err(|_| malformed(path)("not UTF-8 text".into())),
            Err(SessionError::HttpStatus { status: 404 }) => Ok(ExtensionAsset::Stale),
            Err(error) => Err(error),
        }
    }

    /// A page of the caller's top-level, unarchived sessions, most recently changed first, as `sessions.listPage` reads it.
    /// # Errors
    /// What the extension is told: `PermissionDenied` (401, 403), `Unavailable` (5xx), `StaleCursor` (the page before is gone), `HostError` otherwise.
    pub async fn extension_session_rows(
        &self,
        request: &SessionPageRequest,
    ) -> Result<SessionRows, ExtensionHostError> {
        dispatched!(self, {
            let mut query = vec![
                ("limit", request.limit.to_string()),
                ("sort_by", "updated_at".to_owned()),
                ("order", "desc".to_owned()),
                ("kind", "default".to_owned()),
                ("visibility", "all".to_owned()),
                ("include_archived", "false".to_owned()),
            ];
            if let Some(after) = &request.after {
                query.push(("after", after.clone()));
            }
            let failed = || ExtensionHostError::host("Session list request failed");
            let prepared = self
                .prepare("GET", SESSIONS_PATH, &query, None)
                .map_err(|_| failed())?;
            let response = match self.send_checked(prepared, None).await {
                Ok(response) => response,
                Err(SessionError::Unauthorized { .. }) => {
                    return Err(ExtensionHostError::new(
                        "PermissionDenied",
                        "Session list access was denied",
                    ));
                }
                Err(_) => return Err(failed()),
            };
            match response.status {
                200 => {}
                403 => {
                    return Err(ExtensionHostError::new(
                        "PermissionDenied",
                        "Session list access was denied",
                    ));
                }
                status if status >= 500 => {
                    return Err(ExtensionHostError::new(
                        "Unavailable",
                        "Session list is unavailable",
                    ));
                }
                400 if error_code(&response.body).as_deref() == Some("stale_cursor") => {
                    return Err(ExtensionHostError::new(
                        "StaleCursor",
                        "Session list cursor is no longer valid",
                    ));
                }
                status => {
                    return Err(ExtensionHostError::host(format!(
                        "Session list request failed ({status})"
                    )));
                }
            }
            let value: Value = serde_json::from_slice(&response.body)
                .map_err(|_| ExtensionHostError::host("Malformed session list response"))?;
            decode_session_rows(&value, request.limit)
        })
    }
}

#[cfg(test)]
#[path = "extension_reads_tests.rs"]
mod tests;
