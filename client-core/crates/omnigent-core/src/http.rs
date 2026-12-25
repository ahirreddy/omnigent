//! Host HTTP transport contract.

use crate::macros::pub_structs;
use std::fmt;
use std::future::Future;

/// One HTTP header. Names compare case-insensitively.
#[derive(Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct HttpHeader {
    /// Header name as sent or received.
    pub name: String,
    /// Header value.
    pub value: String,
}

impl HttpHeader {
    /// A header from a name and value.
    pub fn new(name: impl Into<String>, value: impl Into<String>) -> Self {
        Self {
            name: name.into(),
            value: value.into(),
        }
    }
}

pub_structs! {
    /// A request the core asks the host to send.
    #[derive(Clone, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct HttpRequest {
        pub method: String => "HTTP method, upper case.",
        pub url: String => "Absolute URL.",
        pub headers: Vec<HttpHeader> => "Headers to send, in order.",
        pub body: Option<Vec<u8>> => "Request body, if any.",
    }
    /// The final response to an [`HttpRequest`], whatever its status.
    #[derive(Clone, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct HttpResponse {
        pub status: u16 => "HTTP status code.",
        pub headers: Vec<HttpHeader> => "Response headers, in order.",
        pub body: Vec<u8> => "Response body.",
    }
}

impl HttpResponse {
    /// First header named `name`, compared case-insensitively.
    #[must_use]
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|header| header.name.eq_ignore_ascii_case(name))
            .map(|header| header.value.as_str())
    }
}

const SENSITIVE_HEADERS: [&str; 5] = [
    "authorization",
    "cookie",
    "set-cookie",
    "proxy-authorization",
    "x-omnigent-code-verifier",
];

fn header_display_value(header: &HttpHeader) -> &str {
    if SENSITIVE_HEADERS
        .iter()
        .any(|name| header.name.eq_ignore_ascii_case(name))
    {
        "<redacted>"
    } else {
        header.value.as_str()
    }
}

impl fmt::Debug for HttpHeader {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("HttpHeader")
            .field("name", &self.name)
            .field("value", &header_display_value(self))
            .finish()
    }
}

struct RedactedHeaders<'a>(&'a [HttpHeader]);

impl fmt::Debug for RedactedHeaders<'_> {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_list()
            .entries(
                self.0
                    .iter()
                    .map(|h| (h.name.as_str(), header_display_value(h))),
            )
            .finish()
    }
}

struct RedactedBody(Option<usize>);

impl fmt::Debug for RedactedBody {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.0 {
            Some(length) => write!(formatter, "<{length} bytes>"),
            None => formatter.write_str("None"),
        }
    }
}

impl fmt::Debug for HttpRequest {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let url = self.url.split_once('?').map_or_else(
            || self.url.clone(),
            |(path, _)| format!("{path}?<redacted>"),
        );
        formatter
            .debug_struct("HttpRequest")
            .field("method", &self.method)
            .field("url", &url)
            .field("headers", &RedactedHeaders(&self.headers))
            .field("body", &RedactedBody(self.body.as_ref().map(Vec::len)))
            .finish()
    }
}

impl fmt::Debug for HttpResponse {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("HttpResponse")
            .field("status", &self.status)
            .field("headers", &RedactedHeaders(&self.headers))
            .field("body", &RedactedBody(Some(self.body.len())))
            .finish()
    }
}

/// Why the host could not produce an HTTP response.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Error))]
pub enum TransportError {
    /// No connection to the server was made, so nothing was sent: no network path, or the server refused the connection or could not be found.
    Offline {
        /// Host-provided detail.
        message: String,
    },
    /// The request did not finish in time.
    Timeout {
        /// Host-provided detail.
        message: String,
    },
    /// The request was cancelled.
    Cancelled,
    /// TLS negotiation or certificate validation failed.
    Tls {
        /// Host-provided detail.
        message: String,
    },
    /// Any other transport failure.
    Other {
        /// Host-provided detail.
        message: String,
    },
}

impl TransportError {
    /// Whether the request never left the host, so a write that failed this way was not delivered.
    #[must_use]
    pub const fn is_unsent(&self) -> bool {
        matches!(self, Self::Offline { .. })
    }
}

impl fmt::Display for TransportError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Offline { message } => write!(f, "offline: {message}"),
            Self::Timeout { message } => write!(f, "timed out: {message}"),
            Self::Cancelled => f.write_str("request cancelled"),
            Self::Tls { message } => write!(f, "TLS error: {message}"),
            Self::Other { message } => f.write_str(message),
        }
    }
}

impl std::error::Error for TransportError {}

#[cfg(feature = "uniffi")]
impl From<uniffi::UnexpectedUniFFICallbackError> for TransportError {
    fn from(error: uniffi::UnexpectedUniFFICallbackError) -> Self {
        Self::Other {
            message: format!("unexpected transport error: {}", error.reason),
        }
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

    #[test]
    fn transport_errors_and_debug_redaction() {
        assert!(
            TransportError::Offline {
                message: "d".into()
            }
            .is_unsent()
        );
        assert!(!TransportError::Cancelled.is_unsent());
        let req = HttpRequest {
            method: "POST".into(),
            url: "https://example.test/oauth/token?code=secret".into(),
            headers: vec![
                HttpHeader::new("Authorization", "Bearer secret"),
                HttpHeader::new("Accept", "application/json"),
            ],
            body: Some(b"secret".to_vec()),
        };
        let dbg = format!("{req:?}");
        assert!(
            !dbg.contains("secret")
                && dbg.contains("application/json")
                && dbg.contains("<6 bytes>")
        );
        let resp = HttpResponse {
            status: 200,
            headers: vec![HttpHeader::new("Set-Cookie", "s=secret")],
            body: b"secret".to_vec(),
        };
        assert!(!format!("{resp:?}").contains("secret"));
    }
}
