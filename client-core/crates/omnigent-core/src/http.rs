//! Host HTTP transport contract.

use crate::macros::{choose, fmt as sfmt, lut, methods, pub_enums, pub_structs, table};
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
