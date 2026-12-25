//! Reads for extension pages: the installed extensions (`GET /v1/extensions`), their bundle assets, and the session list pages the `sessions.listPage` host method answers with.

use serde_json::Value;

use super::requests::{error_code, invalid_input, malformed};
use super::{ClientCore, SessionError};
use crate::extensions::{
    Extension, ExtensionHostError, SessionPageRequest, SessionRows, asset_path, decode_catalog,
    decode_session_rows,
};
use crate::http::HttpTransport;

const CATALOG_PATH: &str = "/v1/extensions";
const SESSIONS_PATH: &str = "/v1/sessions";

client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ExtensionAsset => "Extension bundle asset read result." {
        Loaded { text: String }, Stale,
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// The enabled extensions.
    pub async fn extensions(&self) -> Result<Vec<Extension>, SessionError> {
        match dispatch!(self, self.get_json(CATALOG_PATH, &[]).await) {
            Ok(value) => decode_catalog(&value).map_err(malformed(CATALOG_PATH)),
            Err(SessionError::HttpStatus { status: 404 }) => Ok(Vec::new()),
            Err(error) => Err(error),
        }
    }

    /// Reads the asset at `url`, one of extension `extension_id`'s bundle assets.
    pub async fn extension_asset(
        &self,
        extension_id: &str,
        url: &str,
    ) -> Result<ExtensionAsset, SessionError> {
        let path = asset_path(url, extension_id)
            .ok_or_else(|| invalid_input("not one of the extension's assets"))?;
        match dispatch!(self, self.read(self.prepare("GET", path, &[], None)?).await) {
            Ok(response) => String::from_utf8(response.body)
                .map(|text| ExtensionAsset::Loaded { text })
                .map_err(|_| malformed(path)("not UTF-8 text".into())),
            Err(SessionError::HttpStatus { status: 404 }) => Ok(ExtensionAsset::Stale),
            Err(error) => Err(error),
        }
    }

    /// A page of the caller's top-level, unarchived sessions, most recently changed first, as `sessions.listPage` reads it.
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
            let denied =
                || ExtensionHostError::new("PermissionDenied", "Session list access was denied");
            let failed = || ExtensionHostError::host("Session list request failed");
            let prepared = self
                .prepare("GET", SESSIONS_PATH, &query, None)
                .map_err(|_| failed())?;
            let response = self.send_checked(prepared, None).await.map_err(|err| {
                if matches!(err, SessionError::Unauthorized { .. }) {
                    denied()
                } else {
                    failed()
                }
            })?;
            match response.status {
                200 => {}
                403 => return Err(denied()),
                500.. => {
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
