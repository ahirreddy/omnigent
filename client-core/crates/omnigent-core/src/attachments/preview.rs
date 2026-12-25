//! Reading attachments back: resolving a reference to a session file id, and `GET /v1/sessions/{id}/resources/files/{file_id}/content` with its MIME and size limits.

use url::Url;

use super::policy::is_identifier;
use super::session_resource_url;
use crate::http::{HttpHeader, HttpRequest, HttpResponse};
use crate::macros::{pub_enums, pub_structs, table};

/// Largest attachment previewed natively.
pub const MAX_PREVIEW_BYTES: usize = 10 * 1024 * 1024;

/// Media types that may be previewed, with the fixed extension used for the local copy.
pub const PREVIEW_EXTENSIONS: &[(&str, &str)] = &table! {
    ("application/pdf", "pdf"), ("text/plain", "txt"), ("application/json", "json"),
    ("text/markdown", "txt"), ("text/csv", "csv"), ("image/png", "png"), ("image/jpeg", "jpg"),
    ("image/gif", "gif"), ("image/webp", "webp"), ("image/heic", "heic"), ("image/tiff", "tiff"),
    ("audio/mpeg", "mp3"), ("audio/wav", "wav"), ("audio/x-wav", "wav"), ("audio/mp4", "m4a"),
    ("video/mp4", "mp4"), ("video/quicktime", "mov")
};

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct AttachmentPreview { pub data: Vec<u8>, pub file_extension: &'static str }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum PreviewError {
        #[error("this attachment is not a file of this session")] NotASessionFile,
        #[error("invalid identifier {value:?}")] InvalidIdentifier { value: String },
        #[error("the server redirected the attachment request (HTTP {status})")] RedirectNotAllowed { status: u16 },
        #[error("not signed in")] Unauthorized,
        #[error("not allowed to read this attachment")] Forbidden,
        #[error("attachment request failed with HTTP {status}")] HttpStatus { status: u16 },
        #[error("this file type cannot be safely previewed here; open it in the web app")] UnsupportedMedia { content_type: Option<String> },
        #[error("this file exceeds the 10 MB native preview limit; open it in the web app")] TooLarge,
        #[error("malformed Content-Length {value:?}")] MalformedContentLength { value: String },
    }
}

pub(crate) fn message_image_reference(item_id: &str, index: usize) -> Option<String> {
    (item_id.len() <= 256 && is_identifier(item_id))
        .then(|| format!("message-image/{item_id}/{index}"))
}

pub(crate) fn message_image_path(reference: &str, session_id: &str) -> Option<String> {
    let (item, index) = reference.strip_prefix("message-image/")?.split_once('/')?;
    let index = index.parse::<usize>().ok()?;
    (item.len() <= 256 && is_identifier(item))
        .then(|| format!("/v1/sessions/{session_id}/items/{item}/images/{index}"))
}

/// The file id `reference` names, if it is exactly a file of `session_id` on the server at `base_url` (including its mount path).
#[must_use]
pub fn attachment_file_id(
    base_url: &Url,
    org_id: Option<&str>,
    reference: Option<&str>,
    session_id: &str,
) -> Option<String> {
    let reference = reference.filter(|reference| !reference.is_empty())?;
    if !is_identifier(session_id) {
        return None;
    }
    if is_identifier(reference) {
        return Some(reference.to_owned());
    }
    let base_path = base_url.path().trim_end_matches('/');
    let target = if reference.starts_with("/v1/") || reference.starts_with("v1/") {
        let mut root = base_url.clone();
        root.set_query(None);
        root.set_fragment(None);
        format!(
            "{}{base_path}/{}",
            super::origin_of(&root)?,
            reference.trim_start_matches('/')
        )
    } else {
        reference.to_owned()
    };
    // `Url` resolves dot segments and re-encodes some characters; refuse both up front so the
    // parsed path is exactly what was written.
    let raw_path = target.split(['?', '#']).next().unwrap_or_default();
    if raw_path.contains('%')
        || raw_path
            .split('/')
            .any(|segment| segment == "." || segment == "..")
    {
        return None;
    }
    let url = Url::parse(&target).ok()?;
    let same_origin = url.scheme() == base_url.scheme()
        && url.host_str() == base_url.host_str()
        && url.port_or_known_default() == base_url.port_or_known_default();
    let query_allowed = url
        .query()
        .is_none_or(|query| org_id.is_some_and(|org| query == format!("o={org}")));
    if !same_origin
        || !url.username().is_empty()
        || url.password().is_some()
        || url.fragment().is_some()
        || !query_allowed
        || url.path().contains('%')
    {
        return None;
    }
    let path = url.path().strip_prefix(base_path)?;
    let mut parts = path.strip_prefix("/v1/sessions/")?.split('/');
    let file_id = match (
        parts.next(),
        parts.next(),
        parts.next(),
        parts.next(),
        parts.next(),
        parts.next(),
    ) {
        (Some(session), Some("resources"), Some("files"), Some(file), Some("content"), None)
            if session == session_id && is_identifier(file) =>
        {
            file
        }
        _ => return None,
    };
    Some(file_id.to_owned())
}

/// `GET` for one session file's content.
/// # Errors
/// [`PreviewError::InvalidIdentifier`] for a bad session or file id; nothing must be sent then.
pub fn preview_request(
    base_url: &Url,
    session_id: &str,
    file_id: &str,
) -> Result<HttpRequest, PreviewError> {
    for value in [session_id, file_id] {
        if !is_identifier(value) {
            return Err(PreviewError::InvalidIdentifier {
                value: value.to_owned(),
            });
        }
    }
    let url = session_resource_url(
        base_url,
        session_id,
        &["resources", "files", file_id, "content"],
    );
    Ok(HttpRequest {
        method: "GET".into(),
        url: url.into(),
        headers: vec![HttpHeader::new("Accept", "*/*")],
        body: None,
    })
}

/// The safe extension for a `Content-Type` value; parameters such as `charset` are ignored.
#[must_use]
pub fn preview_extension(content_type: &str) -> Option<&'static str> {
    let media_type = content_type
        .split(';')
        .next()
        .unwrap_or_default()
        .trim()
        .to_ascii_lowercase();
    PREVIEW_EXTENSIONS
        .iter()
        .find(|(candidate, _)| *candidate == media_type)
        .map(|(_, extension)| *extension)
}

/// Maps the response to [`preview_request`].
/// # Errors
/// See [`PreviewError`].
pub fn preview_from_response(response: HttpResponse) -> Result<AttachmentPreview, PreviewError> {
    check_content_status(response.status)?;
    let content_type = response.header("Content-Type");
    let file_extension =
        content_type
            .and_then(preview_extension)
            .ok_or_else(|| PreviewError::UnsupportedMedia {
                content_type: content_type.map(str::to_owned),
            })?;
    if declared_size_exceeds(&response, MAX_PREVIEW_BYTES)?
        || response.body.len() > MAX_PREVIEW_BYTES
    {
        return Err(PreviewError::TooLarge);
    }
    Ok(AttachmentPreview {
        data: response.body,
        file_extension,
    })
}

pub(crate) const fn check_content_status(status: u16) -> Result<(), PreviewError> {
    match status {
        200 => Ok(()),
        300..=399 => Err(PreviewError::RedirectNotAllowed { status }),
        401 => Err(PreviewError::Unauthorized),
        403 => Err(PreviewError::Forbidden),
        status => Err(PreviewError::HttpStatus { status }),
    }
}

pub(crate) fn declared_size_exceeds(
    response: &HttpResponse,
    limit: usize,
) -> Result<bool, PreviewError> {
    let Some(value) = response.header("Content-Length") else {
        return Ok(false);
    };
    let length: u64 = value
        .trim()
        .parse()
        .map_err(|_| PreviewError::MalformedContentLength {
            value: value.to_owned(),
        })?;
    Ok(!usize::try_from(length).is_ok_and(|length| length <= limit))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::attachments::tests::{fixture_json, fixture_lines, with_port};
    use crate::testing::{chk, eqs};
    use base64::Engine;
    use base64::engine::general_purpose::STANDARD;
    use serde_json::Value;
    fn s(v: &Value) -> &str {
        v.as_str().unwrap()
    }
    fn local() -> Url {
        Url::parse("http://127.0.0.1:6767").unwrap()
    }
    fn resp(status: u16, headers: &[(&str, &str)], body: Vec<u8>) -> HttpResponse {
        HttpResponse {
            status,
            headers: headers
                .iter()
                .map(|(n, v)| HttpHeader::new(*n, *v))
                .collect(),
            body,
        }
    }
    fn env_resp(env: &Value) -> HttpResponse {
        let headers = env["headers"].as_object().map_or_else(Vec::new, |h| {
            h.iter()
                .map(|(n, v)| HttpHeader::new(n.clone(), s(v)))
                .collect()
        });
        let body = env.get("response_base64").map_or_else(
            || {
                env.get("response_generated").map_or_else(
                    || s(&env["response"]).as_bytes().to_vec(),
                    |g| {
                        vec![
                            s(&g["fill"]).as_bytes()[0];
                            usize::try_from(g["length"].as_u64().unwrap()).unwrap()
                        ]
                    },
                )
            },
            |b64| STANDARD.decode(s(b64)).unwrap(),
        );
        HttpResponse {
            status: u16::try_from(env["status"].as_u64().unwrap()).unwrap(),
            headers,
            body,
        }
    }

    #[test]
    fn reference_resolution_enforces_session_origin_and_org() {
        let fix = fixture_json(
            "LocalAttachment--ReferenceResolutionAcceptsOnlyExactSessionResources.json",
        );
        let (base, def) = (
            Url::parse(s(&fix["base_url"])).unwrap(),
            s(&fix["session_id"]),
        );
        for c in fix["cases"].as_array().unwrap() {
            assert_eq!(
                attachment_file_id(
                    &base,
                    None,
                    c["reference"].as_str(),
                    c["session_id"].as_str().unwrap_or(def)
                )
                .as_deref(),
                c["expected_file_id"].as_str()
            );
        }
        let p80 = Some("http://127.0.0.1:80/v1/sessions/fixture/resources/files/f/content");
        eqs! {
            attachment_file_id(&local(), None, p80, "fixture") => None;
            attachment_file_id(&Url::parse("http://127.0.0.1").unwrap(), None, p80, "fixture").as_deref() => Some("f");
        }
        let org_fix = fixture_json(
            "DatabricksRouting--AttachmentReferencesResolveWithScopeQueryAndRejectDifferentOrg.json",
        );
        let ob = Url::parse(&format!(
            "{}?o=123",
            with_port(s(&org_fix["server_root"]), "8443")
        ))
        .unwrap();
        let (org, sid, exp) = (
            org_fix["org_id"].as_str(),
            s(&org_fix["session_id"]),
            org_fix["expected_file_id"].as_str(),
        );
        for (key, want) in [("accepted", exp), ("rejected", None)] {
            for item in org_fix[key].as_array().unwrap() {
                assert_eq!(
                    attachment_file_id(&ob, org, Some(&with_port(s(item), "8443")), sid).as_deref(),
                    want
                );
            }
        }
    }

    #[test]
    fn fetch_mime_size_limits_and_http_errors() {
        use PreviewError as E;
        let dec = preview_from_response;
        let req = preview_request(&local(), "fixture", "file_1").unwrap();
        let img = dec(env_resp(&fixture_json("LocalAttachment--ExplicitFetchUsesSessionResourceGETAndPreservesBytesWithoutCredentials.json"))).unwrap();
        let mime = fixture_json(
            "LocalAttachment--SupportedMIMETypesHaveFixedSafeExtensions--mime-table.json",
        );
        let body = s(&mime["response_text"]).as_bytes();
        for c in mime["cases"].as_array().unwrap() {
            assert_eq!(
                dec(resp(
                    200,
                    &[("Content-Type", s(&c["content_type"]))],
                    body.to_vec()
                ))
                .unwrap()
                .file_extension,
                s(&c["expected_extension"])
            );
        }
        for env in fixture_lines("LocalAttachment--UnsupportedActiveOrUnknownMIMEIsRejected.jsonl")
        {
            chk! { dec(env_resp(&env)) => Err(E::UnsupportedMedia { .. }); }
        }
        for name in [
            "LocalAttachment--AdvertisedContentLengthOverLimitIsRejected.json",
            "LocalAttachment--StreamingLengthLimitDoesNotTrustMissingContentLength.json",
        ] {
            assert_eq!(dec(env_resp(&fixture_json(name))), Err(E::TooLarge));
        }
        let cl = |v: &str, b: Vec<u8>| {
            dec(resp(
                200,
                &[("Content-Type", "text/plain"), ("Content-Length", v)],
                b,
            ))
        };
        let errs: Vec<_> = fixture_lines(
            "LocalAttachment--RedirectsDifferentResponseOriginsAndHTTPFailuresAreExplicit.jsonl",
        )
        .iter()
        .filter(|e| e.get("response_url").is_none())
        .map(|e| dec(env_resp(e)).unwrap_err())
        .collect();
        chk! { preview_request(&local(), "../other", "f") => Err(E::InvalidIdentifier { .. }); cl("ten", Vec::new()) => Err(E::MalformedContentLength { .. }); }
        eqs! {
            (req.method.as_str(), req.headers.as_slice()) => ("GET", &[HttpHeader::new("Accept", "*/*")][..]);
            (img.file_extension, img.data.as_slice()) => ("png", &[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a][..]);
            cl("1", vec![b'A'; MAX_PREVIEW_BYTES + 1]) => Err(E::TooLarge);
            errs => [E::RedirectNotAllowed { status: 302 }, E::Unauthorized, E::Forbidden, E::HttpStatus { status: 404 }, E::HttpStatus { status: 500 }];
        }
    }
}
