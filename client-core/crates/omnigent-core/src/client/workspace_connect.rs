use std::collections::BTreeSet;

use base64::Engine as _;
use serde_json::{Value, json};

use super::requests::{malformed_detail, rejected, session_path};
use super::{ClientCore, SessionError, lock};
use crate::http::{HttpHeader, HttpTransport};

pub(super) const SERVICE: &str = "omnigent.api.workspace.v1alpha1.WorkspaceService";
const MAX_BLOB: usize = 10 * 1024 * 1024;

pub(super) fn malformed(detail: impl Into<String>) -> SessionError {
    malformed_detail(detail)
}

pub(super) fn refused(message: impl Into<String>) -> SessionError {
    rejected(422, message)
}

impl<T: HttpTransport> ClientCore<T> {
    pub(super) async fn workspace_capabilities(
        &self,
        session: &str,
        epoch: Option<u64>,
    ) -> Result<BTreeSet<String>, SessionError> {
        let epoch = epoch.unwrap_or_else(|| lock(&self.state).epoch);
        match self
            .workspace_unary_read_at_epoch(session, "GetCapabilities", &json!({}), epoch)
            .await
        {
            Ok(value) => serde_json::from_value(
                value
                    .get("capabilities")
                    .cloned()
                    .unwrap_or_else(|| json!([])),
            )
            .map_err(|error| malformed(format!("GetCapabilities: {error}"))),
            Err(SessionError::HttpStatus { status: 404 | 501 }) => Ok(BTreeSet::new()),
            Err(error) => Err(error),
        }
    }

    pub(super) async fn workspace_unary_read(
        &self,
        session: &str,
        method: &str,
        body: &Value,
    ) -> Result<Value, SessionError> {
        let epoch = lock(&self.state).epoch;
        self.workspace_unary_read_at_epoch(session, method, body, epoch)
            .await
    }

    pub(super) async fn workspace_unary_read_at_epoch(
        &self,
        session: &str,
        method: &str,
        body: &Value,
        epoch: u64,
    ) -> Result<Value, SessionError> {
        let path = session_path(session, &format!("/workspace/{SERVICE}/{method}"))?;
        let mut request = self.prepare("POST", &path, &[], Some(body))?;
        if request.epoch != epoch {
            return Err(SessionError::NotConnected);
        }
        request
            .request
            .headers
            .push(HttpHeader::new("Connect-Protocol-Version", "1"));
        let response = match self.read(request).await {
            Err(SessionError::HttpStatus { status: 503 }) => {
                return Err(SessionError::HostOffline {
                    message: "Can’t reach this session’s machine right now.".to_owned(),
                });
            }
            other => other?,
        };
        serde_json::from_slice(&response.body)
            .map_err(|error| malformed(format!("{method}: {error}")))
    }

    pub(super) async fn workspace_text_stream(
        &self,
        session: &str,
        method: &str,
        body: &Value,
    ) -> Result<String, SessionError> {
        decode_text(&self.workspace_stream(session, method, body, None).await?)
    }

    pub(super) async fn workspace_stream(
        &self,
        session: &str,
        method: &str,
        body: &Value,
        authorized_epoch: Option<u64>,
    ) -> Result<Vec<u8>, SessionError> {
        let path = session_path(session, &format!("/workspace/{SERVICE}/{method}"))?;
        let mut prepared = self.prepare("POST", &path, &[], Some(body))?;
        if authorized_epoch.is_some_and(|epoch| epoch != prepared.epoch) {
            return Err(SessionError::NotConnected);
        }
        prepared.request.headers.retain(|h| {
            !h.name.eq_ignore_ascii_case("Content-Type") && !h.name.eq_ignore_ascii_case("Accept")
        });
        for header in ["Content-Type", "Accept"] {
            prepared
                .request
                .headers
                .push(HttpHeader::new(header, "application/connect+json"));
        }
        prepared
            .request
            .headers
            .push(HttpHeader::new("Connect-Protocol-Version", "1"));
        let bytes = prepared
            .request
            .body
            .take()
            .ok_or_else(|| malformed("Missing Connect request"))?;
        let mut frame = vec![0];
        let len = u32::try_from(bytes.len()).map_err(|_| malformed("Excessive Connect request"))?;
        frame.extend_from_slice(&len.to_be_bytes());
        frame.extend(bytes);
        prepared.request.body = Some(frame);
        Ok(self.read(prepared).await?.body)
    }
}

pub(super) fn decode_text(input: &[u8]) -> Result<String, SessionError> {
    let bytes = decode_blob(input, |meta| {
        if meta["encoding"] == "CONTENT_ENCODING_BINARY" || meta["encoding"] == 2 {
            return Err(refused("This binary file has no text diff."));
        }
        Ok(())
    })?;
    String::from_utf8(bytes).map_err(|_| refused("This binary file has no text diff."))
}

pub(super) fn decode_blob(
    mut input: &[u8],
    check_metadata: impl Fn(&Value) -> Result<(), SessionError>,
) -> Result<Vec<u8>, SessionError> {
    if input.len() > MAX_BLOB * 2 {
        return Err(malformed("Excessive Connect stream"));
    }
    let mut data = Vec::new();
    let mut size = None;
    while let Some((&[flag, a, b, c, d], rest)) = input.split_first_chunk::<5>() {
        let count = usize::try_from(u32::from_be_bytes([a, b, c, d]))
            .map_err(|_| malformed("Excessive Connect frame"))?;
        let (message, remaining) = rest
            .split_at_checked(count)
            .ok_or_else(|| malformed("Truncated Connect frame"))?;
        input = remaining;
        let frame: Value = serde_json::from_slice(message).map_err(|e| malformed(e.to_string()))?;
        if !frame.is_object() {
            return Err(malformed("Invalid Connect message"));
        }
        match flag {
            2 => {
                if let Some(error) = frame.get("error") {
                    if error["code"] == "not_found" {
                        return Err(SessionError::HttpStatus { status: 404 });
                    }
                    return Err(refused(
                        error["message"]
                            .as_str()
                            .unwrap_or("The host could not read this revision."),
                    ));
                }
                if !input.is_empty() || size != Some(data.len()) {
                    return Err(malformed("Incomplete host file"));
                }
                return Ok(data);
            }
            0 if size.is_none() => {
                let meta = frame
                    .get("metadata")
                    .filter(|v| v.is_object())
                    .ok_or_else(|| malformed("Missing file metadata"))?;
                let length = usize::try_from(
                    super::workspace_comparison::wire_count(meta.get("size"))?.unwrap_or(0),
                )
                .map_err(|_| refused("This file exceeds the platform size limit."))?;
                if length > MAX_BLOB || meta.get("truncated").and_then(Value::as_bool) == Some(true)
                {
                    return Err(refused("This host file is too large."));
                }
                check_metadata(meta)?;
                size = Some(length);
                if frame.get("data").is_none() {
                    continue;
                }
            }
            0 if frame.get("metadata").is_none() => {}
            _ => return Err(malformed("Unexpected Connect frame")),
        }
        let chunk = frame
            .get("data")
            .and_then(Value::as_str)
            .ok_or_else(|| malformed("Missing file data"))?;
        if chunk.len() > MAX_BLOB.div_ceil(3) * 4 {
            return Err(malformed("Excessive comparison chunk"));
        }
        base64::engine::general_purpose::STANDARD
            .decode_vec(chunk, &mut data)
            .map_err(|e| malformed(e.to_string()))?;
        if Some(data.len()) > size {
            return Err(malformed("Excessive comparison file data"));
        }
    }
    Err(malformed("Missing terminal Connect frame"))
}
