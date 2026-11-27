//! Motiv8 core: protocol engine and device model for the Shure MV7.
//!
//! See `docs/01-motiv-reverse-engineering.md` for the wire protocol and
//! `docs/02-motiv8-plan.md` for the architecture these modules follow.

pub mod correlate;
pub mod device;
pub mod manager;
pub mod presets;
pub mod protocol;
pub mod session;
pub mod sim;
pub mod transport;

/// Crate version, surfaced through the FFI and CLI.
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

/// USB vendor ID for Shure Inc.
pub const SHURE_VENDOR_ID: u16 = 0x14ED;
/// USB product ID for the MV7.
pub const MV7_PRODUCT_ID: u16 = 0x1012;
/// HID usage page of the vendor control interface (the other interface is consumer control).
pub const CONTROL_USAGE_PAGE: u16 = 0xFF00;
/// Every HID report on the control interface is exactly this many bytes.
pub const REPORT_LEN: usize = 64;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ids_match_reverse_engineering() {
        assert_eq!(SHURE_VENDOR_ID, 5357);
        assert_eq!(MV7_PRODUCT_ID, 4114);
    }
}
