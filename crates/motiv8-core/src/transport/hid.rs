//! [`Transport`] over the MV7's vendor HID interface via hidapi (IOHIDManager on macOS).

use super::{Report, Transport};
use crate::{CONTROL_USAGE_PAGE, MV7_PRODUCT_ID, REPORT_LEN, SHURE_VENDOR_ID};
use hidapi::{HidApi, HidDevice};
use std::io;
use std::time::Duration;

/// A connected MV7 control interface found during enumeration.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Mv7Interface {
    /// Opaque, stable-while-plugged hidapi path (e.g. `DevSrvsID:4294971732`).
    pub path: String,
    pub product: Option<String>,
}

/// Lists connected MV7 control interfaces. Skips the consumer-control
/// ("PlaylistControl") interface, which carries media keys only.
pub fn enumerate(api: &HidApi) -> Vec<Mv7Interface> {
    api.device_list()
        .filter(|d| {
            d.vendor_id() == SHURE_VENDOR_ID
                && d.product_id() == MV7_PRODUCT_ID
                && d.usage_page() == CONTROL_USAGE_PAGE
        })
        .map(|d| Mv7Interface {
            path: d.path().to_string_lossy().into_owned(),
            product: d.product_string().map(str::to_owned),
        })
        .collect()
}

pub struct HidTransport {
    device: HidDevice,
}

impl HidTransport {
    pub fn open(api: &HidApi, path: &str) -> io::Result<Self> {
        let c_path = std::ffi::CString::new(path)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidInput, e))?;
        let device = api.open_path(&c_path).map_err(to_io)?;
        Ok(Self { device })
    }
}

fn to_io(e: hidapi::HidError) -> io::Error {
    io::Error::other(e.to_string())
}

impl Transport for HidTransport {
    fn write_report(&mut self, report: &Report) -> io::Result<()> {
        // hidapi wants the report ID first; the MV7 uses none, so prefix 0.
        let mut buf = [0u8; REPORT_LEN + 1];
        buf[1..].copy_from_slice(report);
        self.device.write(&buf).map_err(to_io)?;
        Ok(())
    }

    fn read_report(&mut self, timeout: Duration) -> io::Result<Option<Report>> {
        let mut buf = [0u8; REPORT_LEN];
        let ms = timeout.as_millis().min(i32::MAX as u128) as i32;
        match self.device.read_timeout(&mut buf, ms).map_err(to_io)? {
            0 => Ok(None),
            _ => Ok(Some(buf)),
        }
    }
}
