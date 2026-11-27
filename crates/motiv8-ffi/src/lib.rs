//! UniFFI bridge exposing `motiv8-core` to the SwiftUI app.

uniffi::setup_scaffolding!();

/// Version of the Rust core, used by the app's About screen and as a bridge smoke test.
#[uniffi::export]
pub fn core_version() -> String {
    motiv8_core::VERSION.to_string()
}
