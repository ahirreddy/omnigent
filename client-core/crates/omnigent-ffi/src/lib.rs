//! `UniFFI` surface of the Omnigent client core.

#![allow(
    missing_docs,
    reason = "UniFFI surface mirrors omnigent-core contracts"
)]
#![allow(
    clippy::multiple_crate_versions,
    reason = "uniffi 0.32 depends on both syn 2 and syn 3; not fixable from this workspace"
)]
#![allow(
    clippy::needless_pass_by_value,
    reason = "UniFFI hands exported functions owned values"
)]
#![allow(
    clippy::must_use_candidate,
    reason = "exported to Swift, where `#[must_use]` has no effect"
)]
#![allow(
    clippy::missing_errors_doc,
    reason = "UniFFI translates Result into Swift throws"
)]
#![allow(
    clippy::struct_excessive_bools,
    reason = "records mirror the core's flags one to one"
)]
#![allow(
    clippy::redundant_pub_crate,
    reason = "crate-internal items of private modules; `pub` would trip rustc's unreachable_pub"
)]

pub mod automations;
pub mod client;
pub mod configuration;
pub mod connection;
pub mod creation;
pub mod decisions;
pub mod errors;
pub mod events;
pub mod harnesses;
pub mod host;
pub mod inbox;
pub mod project_driver;
pub mod pull_request_detail;
pub mod remote_browser;
pub mod server_admin;
pub mod sessions;
pub mod terminal;
pub mod transcript;
pub mod workspace;

mod cache_driver;
mod databricks;
mod engine;
mod list_driver;
mod macros;
mod message_cache;
mod read_driver;
mod runtime;
mod stream_driver;

#[cfg(test)]
mod driver_tests;
#[cfg(test)]
mod errors_tests;
#[cfg(test)]
mod remote_browser_tests;
#[cfg(test)]
mod test_support;

uniffi::setup_scaffolding!();
omnigent_core::uniffi_reexport_scaffolding!();
omnigent_protocol::uniffi_reexport_scaffolding!();

#[must_use]
#[uniffi::export]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_owned()
}
