//! `POST /v1/sessions/{id}/resources/files`: the multipart request and the response mapping.

use serde_json::{Map, Value};
use url::Url;

use super::policy::{MAX_FILES_PER_DRAFT, UploadFile, is_identifier};
use super::session_resource_url;
use crate::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};
use crate::macros::{pub_enums, pub_structs};

/// Largest upload acknowledgement read; a bigger body is not a valid acknowledgement.
pub const MAX_UPLOAD_RESPONSE_BYTES: usize = 64 * 1024;
/// Longest multipart boundary RFC 2046 allows.
pub const MAX_BOUNDARY_LEN: usize = 70;

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct UploadedAttachment => "A file the server has stored, bound to the server, account and session it was uploaded to." {
        pub server_url: Url => "Server base URL (including any mount path) the file was uploaded to.",
        pub user_id: Option<String> => "Confirmed account the upload was made as; `None` on a local single-user server.",
        pub session_id: String => "Session the file belongs to.",
        pub id: String => "Server file id.",
        pub filename: String => "Filename the server reported, or the requested one when it reported none.",
        pub is_image: bool => "Referenced as `input_image` rather than `input_file`.",
    }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum UploadUncertainty => "Why the outcome of an upload is unknown." {
        #[error("{0}")] Transport(TransportError) => "The host got no response.",
        #[error("the server redirected the upload (HTTP {status})")] Redirect { status: u16 => "The 3xx status." } => "The server answered with a redirect, which is never followed.",
        #[error("unexpected upload status HTTP {status}")] UnexpectedStatus { status: u16 => "The status." } => "A status that neither confirms nor rejects the upload (5xx, or a 2xx other than 201).",
        #[error("upload acknowledgement is {len} bytes, over the {MAX_UPLOAD_RESPONSE_BYTES}-byte limit")] BodyTooLarge { len: usize => "Body length." } => "The acknowledgement body exceeds [`MAX_UPLOAD_RESPONSE_BYTES`].",
        #[error("malformed upload acknowledgement: {message}")] MalformedBody { message: String => "What was wrong." } => "The acknowledgement is not the expected JSON.",
        #[error("upload acknowledgement has an invalid file id {id:?}")] InvalidFileId { id: String => "The id as returned." } => "The returned file id is not an identifier.",
        #[error("upload acknowledgement names session {returned:?}")] SessionMismatch { returned: String => "The session id as returned." } => "The acknowledgement names another session.",
        #[error("upload acknowledgement has an empty filename")] EmptyFilename => "Neither the server nor the request had a filename.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum UploadError => "A failed upload, or a reference that cannot be sent." {
        #[error("invalid identifier {value:?}")] InvalidIdentifier { value: String => "The rejected value." } => "A session or file id is not an identifier. Nothing was sent.",
        #[error("invalid multipart boundary {boundary:?}")] InvalidBoundary { boundary: String => "The rejected boundary." } => "The injected multipart boundary is not a valid RFC 2046 boundary. Nothing was sent.",
        #[error("the file contains the multipart boundary")] BoundaryInBody => "The file contains the boundary delimiter; build the request again with another boundary.",
        #[error("not signed in")] Unauthorized => "HTTP 401. The caller must drop the connection and ask for sign-in again.",
        #[error("not allowed to upload to this session")] Forbidden => "HTTP 403.",
        #[error("upload rejected with HTTP {status}")] Rejected { status: u16 => "The status." } => "Any other 4xx: the server definitely did not store the file (for example 413 or 415).",
        #[error("could not reach the server ({0})")] Unreachable(TransportError) => "No connection to the server was made, so the file was not sent; uploading again is safe.",
        #[error("upload confirmation was lost and the file may already be stored; automatic retry is disabled: {0}")] Uncertain(UploadUncertainty) => "The file may or may not be stored. Do not retry automatically.",
        #[error("a message can carry at most {MAX_FILES_PER_DRAFT} attachments, not {count}")] TooManyAttachments { count: usize => "Attachments offered." } => "More attachments than one message may carry.",
        #[error("these attachments belong to a different session or server")] WrongSession => "An attachment belongs to another session, server or account.",
    }
}

impl UploadError {
    /// Whether the file may already be stored, so the upload must not be retried automatically.
    #[must_use]
    pub const fn is_uncertain(&self) -> bool {
        matches!(self, Self::Uncertain(_))
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct UploadTarget => "The server, account and session an upload goes to." {
        pub server_url: Url => "Server base URL, including any mount path. Its query and fragment are not used.",
        pub session_id: String => "Session to upload into.",
        pub user_id: Option<String> => "The connection's confirmed account; `None` on a local single-user server.",
    }
}

fn is_boundary(boundary: &str) -> bool {
    (1..=MAX_BOUNDARY_LEN).contains(&boundary.len())
        && boundary
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"'()+_,-./:=?".contains(&byte))
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack
        .windows(needle.len())
        .any(|window| window == needle)
}

impl UploadTarget {
    /// The multipart upload request for `file`, with the given `boundary` (inject a random one in production and a fixed one in tests).
    /// # Errors
    /// [`UploadError::InvalidIdentifier`], [`UploadError::InvalidBoundary`] or [`UploadError::BoundaryInBody`]; nothing must be sent then.
    pub fn request(&self, file: &UploadFile, boundary: &str) -> Result<HttpRequest, UploadError> {
        if !is_identifier(&self.session_id) {
            return Err(UploadError::InvalidIdentifier {
                value: self.session_id.clone(),
            });
        }
        if !is_boundary(boundary) {
            return Err(UploadError::InvalidBoundary {
                boundary: boundary.to_owned(),
            });
        }
        let delimiter = format!("--{boundary}");
        if contains(file.data(), delimiter.as_bytes()) {
            return Err(UploadError::BoundaryInBody);
        }
        let filename = file.filename().replace('"', "%22");
        let mut body = format!(
            "{delimiter}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"{filename}\"\r\nContent-Type: {}\r\n\r\n",
            file.media_type()
        )
        .into_bytes();
        body.extend_from_slice(file.data());
        body.extend_from_slice(format!("\r\n{delimiter}--\r\n").as_bytes());
        let url = session_resource_url(&self.server_url, &self.session_id, &["resources", "files"]);
        Ok(HttpRequest {
            method: "POST".into(),
            url: url.into(),
            headers: vec![
                HttpHeader::new("Accept", "application/json"),
                HttpHeader::new(
                    "Content-Type",
                    format!("multipart/form-data; boundary={boundary}"),
                ),
            ],
            body: Some(body),
        })
    }

    /// Maps the host's result for [`Self::request`].
    /// # Errors
    /// [`UploadError::Unauthorized`], [`UploadError::Forbidden`] and [`UploadError::Rejected`] when the server refused the file; [`UploadError::Unreachable`] when no connection was made; [`UploadError::Uncertain`] when the outcome is unknown.
    pub fn response(
        &self,
        file: &UploadFile,
        result: Result<HttpResponse, TransportError>,
    ) -> Result<UploadedAttachment, UploadError> {
        let response = result.map_err(|error| {
            if error.is_unsent() {
                UploadError::Unreachable(error)
            } else {
                UploadError::Uncertain(UploadUncertainty::Transport(error))
            }
        })?;
        match response.status {
            201 => {}
            300..=399 => {
                return Err(UploadError::Uncertain(UploadUncertainty::Redirect {
                    status: response.status,
                }));
            }
            401 => return Err(UploadError::Unauthorized),
            403 => return Err(UploadError::Forbidden),
            400..=499 => {
                return Err(UploadError::Rejected {
                    status: response.status,
                });
            }
            status => {
                return Err(UploadError::Uncertain(
                    UploadUncertainty::UnexpectedStatus { status },
                ));
            }
        }
        self.acknowledged(file, &response.body)
            .map_err(UploadError::Uncertain)
    }

    fn acknowledged(
        &self,
        file: &UploadFile,
        body: &[u8],
    ) -> Result<UploadedAttachment, UploadUncertainty> {
        if body.len() > MAX_UPLOAD_RESPONSE_BYTES {
            return Err(UploadUncertainty::BodyTooLarge { len: body.len() });
        }
        let malformed = |message: String| UploadUncertainty::MalformedBody { message };
        let value: Value =
            serde_json::from_slice(body).map_err(|error| malformed(error.to_string()))?;
        let object = value
            .as_object()
            .ok_or_else(|| malformed("expected a JSON object".into()))?;
        let id = optional_string(object, "id")
            .map_err(malformed)?
            .ok_or_else(|| malformed("missing \"id\"".into()))?;
        if !is_identifier(id) {
            return Err(UploadUncertainty::InvalidFileId { id: id.to_owned() });
        }
        if let Some(returned) = optional_string(object, "session_id").map_err(malformed)?
            && returned != self.session_id
        {
            return Err(UploadUncertainty::SessionMismatch {
                returned: returned.to_owned(),
            });
        }
        let metadata_filename = match object.get("metadata") {
            None | Some(Value::Null) => None,
            Some(Value::Object(metadata)) => optional_string(metadata, "filename")
                .map_err(|message| malformed(format!("metadata: {message}")))?,
            Some(_) => return Err(malformed("\"metadata\" is not an object".into())),
        };
        let filename = metadata_filename
            .or(optional_string(object, "name").map_err(malformed)?)
            .unwrap_or_else(|| file.filename());
        if filename.is_empty() {
            return Err(UploadUncertainty::EmptyFilename);
        }
        Ok(self.file_reference(id, filename, file.is_image()))
    }

    pub(crate) fn file_reference(
        &self,
        id: &str,
        filename: &str,
        is_image: bool,
    ) -> UploadedAttachment {
        UploadedAttachment {
            server_url: self.server_url.clone(),
            user_id: self.user_id.clone(),
            session_id: self.session_id.clone(),
            id: id.to_owned(),
            filename: filename.to_owned(),
            is_image,
        }
    }

    /// Checks that `attachments` may be referenced by a message to this target's session: at most [`MAX_FILES_PER_DRAFT`], each uploaded to this server and session as this account (or with no account when `local_single_user`), with valid ids.
    /// # Errors
    /// [`UploadError::InvalidIdentifier`], [`UploadError::TooManyAttachments`] or [`UploadError::WrongSession`]; nothing must be sent then.
    pub fn validate_message_attachments(
        &self,
        attachments: &[UploadedAttachment],
        local_single_user: bool,
    ) -> Result<(), UploadError> {
        if !is_identifier(&self.session_id) {
            return Err(UploadError::InvalidIdentifier {
                value: self.session_id.clone(),
            });
        }
        if attachments.len() > MAX_FILES_PER_DRAFT {
            return Err(UploadError::TooManyAttachments {
                count: attachments.len(),
            });
        }
        let belongs = |attachment: &UploadedAttachment| {
            attachment.session_id == self.session_id
                && attachment.server_url == self.server_url
                && (attachment.user_id == self.user_id
                    || (local_single_user && attachment.user_id.is_none()))
        };
        if !attachments.iter().all(belongs) {
            return Err(UploadError::WrongSession);
        }
        if let Some(bad) = attachments
            .iter()
            .find(|attachment| !is_identifier(&attachment.id))
        {
            return Err(UploadError::InvalidIdentifier {
                value: bad.id.clone(),
            });
        }
        Ok(())
    }
}

fn optional_string<'a>(
    object: &'a Map<String, Value>,
    key: &str,
) -> Result<Option<&'a str>, String> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(value)) => Ok(Some(value)),
        Some(other) => Err(format!("{key:?} is not a string: {other}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::attachments::tests::{fixture_json, fixture_lines, with_port};
    use crate::testing::{chk, eqs, for_cases};
    use base64::Engine;
    use base64::engine::general_purpose::STANDARD;
    use serde_json::json;

    const BOUNDARY: &str = "NativeLab-fixture";
    fn s(v: &Value) -> &str {
        v.as_str().unwrap()
    }
    fn local() -> UploadTarget {
        UploadTarget {
            server_url: Url::parse("http://127.0.0.1:6767").unwrap(),
            session_id: "session_a".into(),
            user_id: None,
        }
    }
    #[allow(clippy::unnecessary_wraps, reason = "shaped like transport result")]
    fn reply(status: u16, body: &Value) -> Result<HttpResponse, TransportError> {
        let body = match body {
            Value::String(text) => text.as_bytes().to_vec(),
            other => other.to_string().into_bytes(),
        };
        Ok(HttpResponse {
            status,
            headers: Vec::new(),
            body,
        })
    }
    fn env_reply(e: &Value) -> Result<HttpResponse, TransportError> {
        match e["error"].as_str() {
            Some("networkConnectionLost") => Err(TransportError::Other {
                message: "lost".into(),
            }),
            Some("cancelled") => Err(TransportError::Cancelled),
            None if e.get("response_url").is_some() => reply(302, &Value::String(String::new())),
            None => reply(
                u16::try_from(e["status"].as_u64().unwrap()).unwrap(),
                &e["response"],
            ),
            Some(other) => panic!("unknown {other}"),
        }
    }

    #[test]
    fn multipart_contract_and_fallback_filenames() {
        let fix = fixture_json(
            "LocalServerUpload--Upload201UsesExactMultipartFieldBytesAndSafeSessionTransport.json",
        );
        let p = &fix["request"]["body"]["multipart"]["part"];
        let file = UploadFile::new(
            s(&p["raw_filename"]),
            None,
            STANDARD.decode(s(&p["bytes_base64"])).unwrap(),
        )
        .unwrap();
        let target = local();
        let req = target.request(&file, BOUNDARY).unwrap();
        assert!(
            req.url.ends_with(s(&fix["request"]["path"]))
                && !req
                    .headers
                    .iter()
                    .any(|h| ["Authorization", "Cookie", "Origin"].contains(&h.name.as_str()))
        );
        let mut body = format!("--{BOUNDARY}\r\nContent-Disposition: form-data; name=\"{}\"; filename=\"{}\"\r\nContent-Type: {}\r\n\r\n", s(&p["name"]), s(&p["filename"]), s(&p["content_type"])).into_bytes();
        body.extend_from_slice(file.data());
        body.extend_from_slice(format!("\r\n--{BOUNDARY}--\r\n").as_bytes());
        let up = target
            .response(&file, reply(201, &fix["response"]))
            .unwrap();
        assert!(up.is_image);
        let fb = fixture_json("LocalServerUpload--UploadFallbackFilenameMatchesWebContract.json");
        let src = UploadFile::new("actual.swift", None, Vec::new()).unwrap();
        let r1 = target.response(&src, reply(201, &fb["response"])).unwrap();
        let r2 = target
            .response(
                &src,
                reply(
                    201,
                    &json!({"id": "f", "name": "notes.txt", "session_id": "session_a"}),
                ),
            )
            .unwrap();
        eqs! {
            (req.method.as_str(), req.body) => ("POST", Some(body));
            (up.id.as_str(), up.filename.as_str(), r1.filename.as_str(), r2.filename.as_str()) => ("file_exact", "server-name.png", "actual.swift", "notes.txt");
        }
    }

    #[test]
    fn upload_errors_and_request_validation() {
        use UploadError as E;
        let file = UploadFile::new("notes.txt", None, Vec::new()).unwrap();
        let t = local();
        let err = |r| t.response(&file, r).unwrap_err();
        let lines =
            fixture_lines("LocalServerUpload--IndeterminateUploadFailuresDoNotRetryPOST.jsonl");
        assert!(lines.len() == 6 && lines.iter().all(|env| err(env_reply(env)).is_uncertain()));
        for_cases! { (st, body) in {
            (200, json!({"id": "f"})); (201, json!({"id": "f", "session_id": "b"}));
            (201, json!({"id": "f", "metadata": {"filename": ""}}));
            (201, Value::String(" ".repeat(MAX_UPLOAD_RESPONSE_BYTES + 1)));
        } { assert!(err(reply(st, &body)).is_uncertain()); }}
        let offline = TransportError::Offline {
            message: "down".into(),
        };
        let rej: Vec<_> = fixture_lines(
            "LocalServerUpload--RejectedUploadCanBeReportedWithoutSendingTranscriptMessage.jsonl",
        )
        .iter()
        .map(|e| err(env_reply(e)))
        .collect();
        let mut bad = local();
        bad.session_id = "../x".into();
        let long_b = "b".repeat(MAX_BOUNDARY_LEN + 1);
        for b in ["", "has space", "crlf\r\n", &long_b] {
            chk! { t.request(&file, b) => Err(E::InvalidBoundary { .. }); }
        }
        let coll = UploadFile::new("n.txt", None, b"x\r\n--NativeLab-fixture--".to_vec()).unwrap();
        let mut mounted = local();
        mounted.server_url = Url::parse("https://h.example.com/api/2.0/omnigent/?o=1").unwrap();
        assert!(
            mounted
                .request(&file, BOUNDARY)
                .unwrap()
                .url
                .ends_with("/api/2.0/omnigent/v1/sessions/session_a/resources/files")
        );
        eqs! {
            err(Err(offline.clone())) => E::Unreachable(offline);
            rej => [E::Forbidden, E::Rejected { status: 413 }, E::Rejected { status: 415 }, E::Unauthorized];
            t.request(&coll, BOUNDARY) => Err(E::BoundaryInBody);
        }
        chk! { bad.request(&file, BOUNDARY) => Err(E::InvalidIdentifier { .. }); }
    }

    #[test]
    fn attachment_scope_and_limits() {
        use UploadError as E;
        let t = local();
        let fix = fixture_json(
            "HostedServerAuthentication--AttachmentReferencesStayWithinMountAndIdentity.json",
        );
        let base = Url::parse(&format!(
            "{}{}",
            with_port(s(&fix["server_root"]), "8443"),
            s(&fix["mount"])
        ))
        .unwrap();
        let (sid, exp) = (s(&fix["session_id"]), s(&fix["expected_file_id"]));
        for (key, want) in [("accepted", Some(exp)), ("rejected", None)] {
            for raw in fix[key].as_array().unwrap() {
                assert_eq!(
                    crate::attachments::attachment_file_id(
                        &base,
                        None,
                        Some(&with_port(s(raw), "8443")),
                        sid
                    )
                    .as_deref(),
                    want
                );
            }
        }
        let mk = |u: &Url, user_id: Option<String>, sid: &str, id: &str| UploadedAttachment {
            server_url: u.clone(),
            user_id,
            session_id: sid.into(),
            id: id.into(),
            filename: "x.txt".into(),
            is_image: false,
        };
        let mut hosted = local();
        (hosted.server_url, hosted.session_id, hosted.user_id) =
            (base.clone(), sid.into(), Some("alice".into()));
        for c in fix["identity_cases"].as_array().unwrap() {
            assert_eq!(
                hosted.validate_message_attachments(
                    &[mk(
                        &base,
                        c["user_id"].as_str().map(str::to_owned),
                        sid,
                        exp
                    )],
                    false
                ),
                Err(E::WrongSession)
            );
        }
        let val = |atts: &[UploadedAttachment]| t.validate_message_attachments(atts, true);
        let ok = mk(&t.server_url, None, "session_a", "file_x");
        eqs! {
            val(std::slice::from_ref(&ok)) => Ok(());
            val(&[mk(&t.server_url, None, "b", "f")]) => Err(E::WrongSession);
        }
        chk! {
            val(&[mk(&t.server_url, None, "session_a", "../x")]) => Err(E::InvalidIdentifier { .. });
            val(&vec![ok; MAX_FILES_PER_DRAFT + 1]) => Err(E::TooManyAttachments { .. });
        }
    }
}
