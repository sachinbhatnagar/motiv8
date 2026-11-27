//! Report-level I/O. The hidapi implementation lands in Phase 2; the simulator
//! implements the same trait so everything above it is testable without hardware.

use crate::REPORT_LEN;
use std::io;
use std::time::Duration;

/// One 64-byte HID report on the MV7 control interface.
pub type Report = [u8; REPORT_LEN];

/// Raw access to a device's control interface.
pub trait Transport: Send {
    /// Writes one output report (no report ID byte; the implementation adds it if needed).
    fn write_report(&mut self, report: &Report) -> io::Result<()>;

    /// Reads one input report, or `Ok(None)` if none arrived within `timeout`.
    fn read_report(&mut self, timeout: Duration) -> io::Result<Option<Report>>;
}

pub mod hid;
