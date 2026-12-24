//! HTTP records shared by every host transport. `Debug` redacts credentials and bodies.

pub use omnigent_core::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};

#[cfg(test)]
#[path = "http_tests.rs"]
mod tests;
