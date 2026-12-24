//! Swift binding generator pinned to the workspace's `uniffi` version, emitting combined C
//! headers and `module.modulemap` across `omnigent-protocol`, `omnigent-core`, and `omnigent-ffi`.

#![allow(
    clippy::multiple_crate_versions,
    reason = "uniffi 0.32 depends on both syn 2 and syn 3; not fixable from this workspace"
)]

fn main() {
    uniffi::uniffi_bindgen_swift();
}
