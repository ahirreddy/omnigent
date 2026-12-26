//! Host HTTP transport contract.

use crate::macros::{choose, fmt as sfmt, lut, methods, pub_enums, pub_structs, table};
use serde_json::Value;
use std::fmt;
use std::future::Future;

pub_structs! {
    #[derive(Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct HttpHeader { pub name: String, pub value: String }
    #[derive(Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct HttpRequest { pub method: String, pub url: String, pub headers: Vec<HttpHeader>, pub body: Option<Vec<u8>> }
    #[derive(Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct HttpResponse { pub status: u16, pub headers: Vec<HttpHeader>, pub body: Vec<u8> }
}
pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash, thiserror::Error)] #[cfg_attr(feature = "uniffi", derive(uniffi::Error))] pub enum TransportError {
        #[error("offline: {message}")] Offline { message: String },
        #[error("timed out: {message}")] Timeout { message: String },
        #[error("request cancelled")] Cancelled,
        #[error("TLS error: {message}")] Tls { message: String },
        #[error("{message}")] Other { message: String },
    }
}

const SENSITIVE_HEADERS: [&str; 5] = table! { "authorization", "cookie", "set-cookie", "proxy-authorization", "x-omnigent-code-verifier" };
pub(crate) const MAX_ERROR_MESSAGE_CHARS: usize = 1000;
/// Longest multipart boundary RFC 2046 allows.
pub const MAX_BOUNDARY_LEN: usize = 70;

/// Parsed JSON error body shared across REST clients.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct ErrorBody {
    pub(crate) code: Option<String>,
    pub(crate) message: Option<String>,
    pub(crate) error_string: Option<String>,
    pub(crate) detail_json: Option<String>,
    pub(crate) detail_messages: Option<String>,
    pub(crate) reachable_roots: Vec<String>,
}

impl ErrorBody {
    pub(crate) fn from_bytes(body: &[u8]) -> Self {
        serde_json::from_slice::<Value>(body)
            .map_or_else(|_| Self::default(), |v| Self::from_value(&v))
    }

    pub(crate) fn from_value(value: &Value) -> Self {
        let cap = |t: &str| t.chars().take(MAX_ERROR_MESSAGE_CHARS).collect::<String>();
        let text = |v: Option<&Value>| {
            v.and_then(Value::as_str)
                .map(str::trim)
                .filter(|t| !t.is_empty())
                .map(cap)
        };
        let error_string = value
            .get("error")
            .and_then(Value::as_str)
            .map(str::to_owned);
        let detail = value.get("detail");
        let detail_text = text(detail).or_else(|| text(detail.and_then(|d| d.get("message"))));
        let (detail_json, detail_messages) = match detail {
            Some(d @ Value::Array(items)) => {
                let joined = items
                    .iter()
                    .filter_map(|i| i.get("msg").and_then(Value::as_str))
                    .collect::<Vec<_>>()
                    .join("; ");
                (
                    Some(cap(&d.to_string())),
                    (!joined.is_empty()).then(|| cap(&joined)),
                )
            }
            _ => (None, None),
        };
        match value.get("error") {
            Some(Value::Object(err)) => Self {
                code: text(err.get("code")),
                message: text(err.get("message")).or(detail_text),
                error_string,
                detail_json,
                detail_messages,
                reachable_roots: err
                    .get("reachable_roots")
                    .and_then(Value::as_array)
                    .map(|r| {
                        r.iter()
                            .filter_map(Value::as_str)
                            .map(str::to_owned)
                            .collect()
                    })
                    .unwrap_or_default(),
            },
            Some(err @ Value::String(_)) => Self {
                message: text(Some(err)).or(detail_text),
                error_string,
                detail_json,
                detail_messages,
                ..Self::default()
            },
            _ => Self {
                message: detail_text,
                error_string,
                detail_json,
                detail_messages,
                ..Self::default()
            },
        }
    }

    pub(crate) fn message_or(&self, fallback: impl FnOnce() -> String) -> String {
        self.message.clone().unwrap_or_else(fallback)
    }
}

/// One part in a `multipart/form-data` request body.
pub(crate) struct MultipartPart<'a> {
    pub(crate) name: &'a str,
    pub(crate) filename: Option<&'a str>,
    pub(crate) content_type: &'a str,
    pub(crate) bytes: &'a [u8],
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum MultipartError {
    InvalidBoundary,
    BoundaryInBody,
}

pub(crate) fn multipart_body(
    parts: &[MultipartPart<'_>],
    boundary: &str,
) -> Result<Vec<u8>, MultipartError> {
    let valid_boundary = (1..=MAX_BOUNDARY_LEN).contains(&boundary.len())
        && boundary
            .bytes()
            .all(|x| x.is_ascii_alphanumeric() || b"'()+_,-./:=?".contains(&x));
    if !valid_boundary {
        return Err(MultipartError::InvalidBoundary);
    }
    let delimiter = sfmt! { "--{boundary}" };
    if parts.iter().any(|p| {
        p.bytes
            .windows(delimiter.len())
            .any(|w| w == delimiter.as_bytes())
    }) {
        return Err(MultipartError::BoundaryInBody);
    }
    let mut body = Vec::new();
    for part in parts {
        let filename = part
            .filename
            .map(|n| sfmt! { "; filename=\"{n}\"" })
            .unwrap_or_default();
        body.extend_from_slice(
            sfmt! { "{delimiter}\r\nContent-Disposition: form-data; name=\"{}\"{filename}\r\nContent-Type: {}\r\n\r\n", part.name, part.content_type }.as_bytes(),
        );
        body.extend_from_slice(part.bytes);
        body.extend_from_slice(b"\r\n");
    }
    body.extend_from_slice(sfmt! { "{delimiter}--\r\n" }.as_bytes());
    Ok(body)
}

impl HttpHeader {
    methods! { pub fn new(name: impl Into<String>, value: impl Into<String>) -> Self => "A header from a name and value." { Self { name: name.into(), value: value.into() } } }
}
impl HttpResponse {
    methods! {
        #[must_use] pub fn header(&self, name: &str) -> Option<&str> => "First header named `name`, compared case-insensitively." {
            self.headers.iter().find(|h| h.name.eq_ignore_ascii_case(name)).map(|h| h.value.as_str())
        }
    }
}
impl TransportError {
    methods! {
        #[must_use] pub const fn is_unsent(&self) -> bool => "Whether the request never left the host, so a write that failed this way was not delivered." { matches!(self, Self::Offline { .. }) }
    }
}
#[cfg(feature = "uniffi")]
impl From<uniffi::UnexpectedUniFFICallbackError> for TransportError {
    fn from(error: uniffi::UnexpectedUniFFICallbackError) -> Self {
        Self::Other {
            message: sfmt! { "unexpected transport error: {}", error.reason },
        }
    }
}

methods! {
    fn header_display_value(header: &HttpHeader) -> &str {
        choose! { SENSITIVE_HEADERS.iter().any(|n| header.name.eq_ignore_ascii_case(n)) => "<redacted>"; header.value.as_str() }
    }
}
struct RedactedHeaders<'a>(&'a [HttpHeader]);
struct RedactedBody(Option<usize>);

impl fmt::Debug for HttpHeader {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("HttpHeader")
            .field("name", &self.name)
            .field("value", &header_display_value(self))
            .finish()
    }
}
impl fmt::Debug for RedactedHeaders<'_> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_list()
            .entries(
                self.0
                    .iter()
                    .map(|h| (h.name.as_str(), header_display_value(h))),
            )
            .finish()
    }
}
impl fmt::Debug for RedactedBody {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        lut! { self.0; Some(len) => write!(f, "<{len} bytes>"); None => f.write_str("None"); }
    }
}
impl fmt::Debug for HttpRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let url = self
            .url
            .split_once('?')
            .map_or_else(|| self.url.clone(), |(p, _)| sfmt! { "{p}?<redacted>" });
        f.debug_struct("HttpRequest")
            .field("method", &self.method)
            .field("url", &url)
            .field("headers", &RedactedHeaders(&self.headers))
            .field("body", &RedactedBody(self.body.as_ref().map(Vec::len)))
            .finish()
    }
}
impl fmt::Debug for HttpResponse {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("HttpResponse")
            .field("status", &self.status)
            .field("headers", &RedactedHeaders(&self.headers))
            .field("body", &RedactedBody(Some(self.body.len())))
            .finish()
    }
}

/// Sends one request and returns the final response.
pub trait HttpTransport {
    /// Sends `request`.
    fn send(
        &self,
        request: HttpRequest,
    ) -> impl Future<Output = Result<HttpResponse, TransportError>>;
}

#[cfg(test)]
mod tests {
    use super::{HttpHeader, HttpRequest, HttpResponse, TransportError};
    use crate::macros::build;
    use crate::testing::asserts;

    #[test]
    fn transport_errors_and_debug_redaction() {
        let req = build! { HttpRequest { method: "POST".into(), url: "https://example.test/oauth/token?code=secret".into(), headers: vec![HttpHeader::new("Authorization", "Bearer secret"), HttpHeader::new("Accept", "application/json")], body: Some(b"secret".to_vec()) } };
        let resp = build! { HttpResponse { status: 200, headers: vec![HttpHeader::new("Set-Cookie", "s=secret")], body: b"secret".to_vec() } };
        let dbg = format!("{req:?}");
        asserts! {
            TransportError::Offline { message: "d".into() }.is_unsent(); !TransportError::Cancelled.is_unsent();
            !dbg.contains("secret") && dbg.contains("application/json") && dbg.contains("<6 bytes>"); !format!("{resp:?}").contains("secret");
        }
    }
}
