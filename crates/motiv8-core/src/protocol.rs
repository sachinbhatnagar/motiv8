//! Wire format of the MV7 control interface.
//!
//! Commands are ASCII text zero-padded into one 64-byte HID report. Replies are
//! newline-terminated ASCII lines, one per 64-byte report, padded with NULs.
//! See `docs/01-motiv-reverse-engineering.md` sections 4 and 9.

use crate::REPORT_LEN;
use thiserror::Error;

/// Problems building a command before it reaches the device.
#[derive(Debug, Clone, Error, PartialEq, Eq)]
pub enum ProtocolError {
    #[error("command is {0} bytes, the maximum is {REPORT_LEN}")]
    CommandTooLong(usize),
    #[error("command must be printable ASCII without newlines: {0:?}")]
    InvalidCommand(String),
}

/// Encodes a text command into one output report (without a report ID byte).
pub fn encode_command(command: &str) -> Result<[u8; REPORT_LEN], ProtocolError> {
    if command.is_empty() || !command.bytes().all(|b| (0x20..0x7F).contains(&b)) {
        return Err(ProtocolError::InvalidCommand(command.to_string()));
    }
    if command.len() > REPORT_LEN {
        return Err(ProtocolError::CommandTooLong(command.len()));
    }
    let mut report = [0u8; REPORT_LEN];
    report[..command.len()].copy_from_slice(command.as_bytes());
    Ok(report)
}

/// Encodes a reply line into an input report. Used by the simulator.
pub fn encode_reply_line(line: &str) -> [u8; REPORT_LEN] {
    let mut report = [0u8; REPORT_LEN];
    let bytes = line.as_bytes();
    let n = bytes.len().min(REPORT_LEN - 1);
    report[..n].copy_from_slice(&bytes[..n]);
    report[n] = b'\n';
    report
}

/// Turns a stream of input reports into complete text lines.
///
/// Every reply observed so far fits in one report, but buffering across reports
/// keeps us correct if a future firmware splits a long line.
#[derive(Debug, Default)]
pub struct LineFramer {
    partial: Vec<u8>,
}

impl LineFramer {
    pub fn new() -> Self {
        Self::default()
    }

    /// Feeds one report and returns every line it completed.
    pub fn push_report(&mut self, report: &[u8]) -> Vec<String> {
        let mut lines = Vec::new();
        for &byte in report.iter().filter(|&&b| b != 0) {
            if byte == b'\n' {
                let line = String::from_utf8_lossy(&self.partial)
                    .trim_end()
                    .to_string();
                self.partial.clear();
                if !line.is_empty() {
                    lines.push(line);
                }
            } else {
                self.partial.push(byte);
            }
        }
        lines
    }
}

/// Error replies the firmware sends instead of a value.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DeviceError {
    /// `No such command: <name>`
    NoSuchCommand(String),
    /// A bare "not valid" / `[Failed]` style rejection not tied to a block
    /// (e.g. an out-of-range or malformed value).
    Rejected(String),
    /// `Locked`: the setting can't change right now. Seen for `inputGain`
    /// while Auto Level owns the gain, and by MOTIV when the panel is locked.
    Locked,
}

/// Payload of a `block <ID> ...` reply.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BlockData {
    /// Upper-case hex word(s) as sent by the device.
    Hex(String),
    /// `block <ID> Not valid`: the block does not exist on this device.
    NotValid,
}

/// One parsed reply line.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Reply {
    /// `key=value`, value trimmed but otherwise raw (e.g. `27dB`).
    Value {
        key: String,
        value: String,
    },
    /// `block 1F 00000001`
    Block {
        id: u8,
        data: BlockData,
    },
    /// `OK` (e.g. after `identify`)
    Ok,
    Error(DeviceError),
    /// Anything else, such as the bare `getSN` reply or `help` output.
    Text(String),
}

/// Parses one line produced by [`LineFramer`].
pub fn parse_line(line: &str) -> Reply {
    let line = line.trim();
    if line == "OK" {
        return Reply::Ok;
    }
    if let Some(rest) = line.strip_prefix("block ") {
        let mut parts = rest.splitn(2, ' ');
        let id = parts.next().and_then(|h| u8::from_str_radix(h, 16).ok());
        let payload = parts.next().unwrap_or("").trim();
        if let Some(id) = id {
            let data = if payload.eq_ignore_ascii_case("not valid") {
                BlockData::NotValid
            } else {
                BlockData::Hex(payload.to_ascii_uppercase())
            };
            return Reply::Block { id, data };
        }
    }
    if line == "Locked" {
        return Reply::Error(DeviceError::Locked);
    }
    let lower = line.to_ascii_lowercase();
    if lower.starts_with("no such command") {
        let name = line.split_once(':').map(|(_, n)| n.trim()).unwrap_or("");
        return Reply::Error(DeviceError::NoSuchCommand(name.to_string()));
    }
    if lower.contains("not valid") || lower.contains("[failed]") {
        return Reply::Error(DeviceError::Rejected(line.to_string()));
    }
    if let Some((key, value)) = line.split_once('=') {
        if !key.is_empty() && !key.contains(' ') {
            return Reply::Value {
                key: key.to_string(),
                value: value.trim().to_string(),
            };
        }
    }
    Reply::Text(line.to_string())
}

/// Parses a decibel value such as `27dB` or `-5dB`.
pub fn parse_db(value: &str) -> Option<i16> {
    value.trim().trim_end_matches("dB").trim().parse().ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_command_zero_padded() {
        let r = encode_command("micMute").unwrap();
        assert_eq!(&r[..7], b"micMute");
        assert!(r[7..].iter().all(|&b| b == 0));
    }

    #[test]
    fn rejects_bad_commands() {
        assert_eq!(
            encode_command(&"x".repeat(65)),
            Err(ProtocolError::CommandTooLong(65))
        );
        assert!(matches!(
            encode_command("a\nb"),
            Err(ProtocolError::InvalidCommand(_))
        ));
        assert!(matches!(
            encode_command(""),
            Err(ProtocolError::InvalidCommand(_))
        ));
    }

    #[test]
    fn framer_strips_nuls_and_splits_lines() {
        let mut f = LineFramer::new();
        assert_eq!(
            f.push_report(&encode_reply_line("inputGain=27dB")),
            vec!["inputGain=27dB"]
        );
        // A line split across two reports.
        assert!(f.push_report(b"CurrentRa\0\0").is_empty());
        assert_eq!(f.push_report(b"te=44100\n\0"), vec!["CurrentRate=44100"]);
    }

    #[test]
    fn framer_trims_trailing_space() {
        let mut f = LineFramer::new();
        assert_eq!(
            f.push_report(b"pkgVersion=1.2.19 \n"),
            vec!["pkgVersion=1.2.19"]
        );
    }

    #[test]
    fn parses_every_reply_shape() {
        assert_eq!(
            parse_line("inputGain=27dB"),
            Reply::Value {
                key: "inputGain".into(),
                value: "27dB".into()
            }
        );
        assert_eq!(
            parse_line("getSAPSN="),
            Reply::Value {
                key: "getSAPSN".into(),
                value: "".into()
            }
        );
        assert_eq!(
            parse_line("block 22 002026F3004026E7"),
            Reply::Block {
                id: 0x22,
                data: BlockData::Hex("002026F3004026E7".into())
            }
        );
        assert_eq!(
            parse_line("block 7E Not valid"),
            Reply::Block {
                id: 0x7E,
                data: BlockData::NotValid
            }
        );
        assert_eq!(parse_line("OK"), Reply::Ok);
        assert_eq!(parse_line("Locked"), Reply::Error(DeviceError::Locked));
        assert!(matches!(
            parse_line("[Failed]"),
            Reply::Error(DeviceError::Rejected(_))
        ));
        assert_eq!(parse_line("dspBooted"), Reply::Text("dspBooted".into()));
        assert_eq!(
            parse_line("No such command: bogusCmd"),
            Reply::Error(DeviceError::NoSuchCommand("bogusCmd".into()))
        );
        assert_eq!(
            parse_line("00000000000000000000"),
            Reply::Text("00000000000000000000".into())
        );
        assert_eq!(
            parse_line("audioMute      micMute        volume         inputGain"),
            Reply::Text("audioMute      micMute        volume         inputGain".into())
        );
    }

    #[test]
    fn parses_decibels() {
        assert_eq!(parse_db("27dB"), Some(27));
        assert_eq!(parse_db("-5dB"), Some(-5));
        assert_eq!(parse_db("loud"), None);
    }
}
