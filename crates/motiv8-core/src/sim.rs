//! A simulated MV7 seeded from real transcripts.
//!
//! Reads replay exactly what the hardware said. Writes are modelled on what
//! MOTIV expects (the device echoes the new value); that assumption is checked
//! by the hardware-in-the-loop suite in Phase 2.

use crate::protocol::{BlockData, Reply, encode_reply_line, parse_line};
use crate::transport::{Report, Transport};
use std::collections::{BTreeMap, VecDeque};
use std::io;
use std::time::Duration;

/// Transcript captured from a real MV7 (pkg 1.2.19), serials redacted.
pub const MV7_TRANSCRIPT: &str = include_str!("../tests/fixtures/mv7-pkg-1.2.19.transcript");

/// Parses a transcript into `(command, reply lines)` pairs.
pub fn parse_transcript(text: &str) -> Vec<(String, Vec<String>)> {
    let mut exchanges: Vec<(String, Vec<String>)> = Vec::new();
    for line in text.lines() {
        if let Some(cmd) = line.strip_prefix("> ") {
            exchanges.push((cmd.to_string(), Vec::new()));
        } else if let Some(reply) = line.strip_prefix("< ") {
            if let Some((_, replies)) = exchanges.last_mut() {
                replies.push(reply.trim_end().to_string());
            }
        }
    }
    exchanges
}

#[derive(Debug, Clone)]
pub struct SimulatedMv7 {
    values: BTreeMap<String, String>,
    blocks: BTreeMap<u8, String>,
    /// Commands whose replies are not simple values (getSN, identify, help, getSampleRate...).
    canned: BTreeMap<String, Vec<String>>,
}

impl Default for SimulatedMv7 {
    fn default() -> Self {
        Self::from_transcript(MV7_TRANSCRIPT)
    }
}

impl SimulatedMv7 {
    pub fn from_transcript(text: &str) -> Self {
        let mut sim = Self {
            values: BTreeMap::new(),
            blocks: BTreeMap::new(),
            canned: BTreeMap::new(),
        };
        for (cmd, replies) in parse_transcript(text) {
            match replies.as_slice() {
                [single] => match parse_line(single) {
                    Reply::Value { key, value } if key == cmd => {
                        sim.values.insert(key, value);
                    }
                    Reply::Block {
                        id,
                        data: BlockData::Hex(hex),
                    } => {
                        sim.blocks.insert(id, hex);
                    }
                    _ => {
                        sim.canned.insert(cmd, replies);
                    }
                },
                _ => {
                    sim.canned.insert(cmd, replies);
                }
            }
        }
        sim
    }

    /// Current raw value of a plain setting, e.g. `"27dB"` for `inputGain`.
    pub fn value(&self, key: &str) -> Option<&str> {
        self.values.get(key).map(String::as_str)
    }

    pub fn block(&self, id: u8) -> Option<&str> {
        self.blocks.get(&id).map(String::as_str)
    }

    /// Handles one command and returns the reply lines the device would send.
    pub fn handle(&mut self, command: &str) -> Vec<String> {
        if let Some(replies) = self.canned.get(command) {
            return replies.clone();
        }
        let mut words = command.split_whitespace();
        let name = words.next().unwrap_or_default();
        let args: Vec<&str> = words.collect();
        match (name, args.as_slice()) {
            ("getBlock", [id]) => vec![self.block_reply(id)],
            ("setBlock", [id, hex]) => {
                if let Ok(n) = u8::from_str_radix(id, 16) {
                    if self.blocks.contains_key(&n) {
                        self.blocks.insert(n, hex.to_ascii_uppercase());
                    }
                }
                vec![self.block_reply(id)]
            }
            (key, []) if self.values.contains_key(key) => {
                vec![format!("{key}={}", self.values[key])]
            }
            ("bootDSP", _) => vec!["dspBooted".into()],
            // Auto Level owns the gain: the real device answers `Locked`.
            ("inputGain", [_]) if self.value("dspMode") != Some("1") => vec!["Locked".into()],
            ("inputGain", [value]) => {
                // Rounds down to the 1.5 dB grid and clamps to 0..=36. A value
                // that rounds to the current gain without being exact fails.
                let Ok(db) = value.parse::<f32>() else {
                    return vec!["[Failed]".into()];
                };
                let grid = ((db / 1.5).floor() * 1.5).clamp(0.0, 36.0);
                let current: f32 = self.values["inputGain"]
                    .trim_end_matches("dB")
                    .parse()
                    .unwrap_or(-1.0);
                if grid == current && db != current {
                    return vec!["[Failed]".into()];
                }
                let text = if grid.fract() == 0.0 {
                    format!("{grid:.0}dB")
                } else {
                    format!("{grid:.2}dB")
                };
                self.values.insert("inputGain".into(), text);
                vec![format!("inputGain={}", self.values["inputGain"])]
            }
            ("volume", [value]) => {
                let Ok(db) = value.parse::<f32>() else {
                    return vec!["[Failed]".into()];
                };
                let v = (db.trunc() as i16).clamp(-20, 0);
                self.values.insert("volume".into(), format!("{v}dB"));
                vec![format!("volume={v}dB")]
            }
            (key, [value]) if self.values.contains_key(key) => {
                let current = &self.values[key];
                let stored = if current == "on" || current == "off" {
                    if *value != "on" && *value != "off" {
                        return vec!["[Failed]".into()];
                    }
                    value.to_string()
                } else {
                    value.to_string()
                };
                self.values.insert(key.to_string(), stored);
                vec![format!("{key}={}", self.values[key])]
            }
            _ => vec![format!("No such command: {name}")],
        }
    }

    /// Simulates a touch-panel change; returns the unsolicited line the device pushes.
    pub fn panel(&mut self, key: &str, value: &str) -> String {
        self.values.insert(key.to_string(), value.to_string());
        format!("{key}={value}")
    }

    fn block_reply(&self, id: &str) -> String {
        let id = id.to_ascii_uppercase();
        match u8::from_str_radix(&id, 16)
            .ok()
            .and_then(|n| self.blocks.get(&n))
        {
            Some(hex) => format!("block {id} {hex}"),
            None => format!("block {id} Not valid"),
        }
    }
}

/// [`Transport`] backed by a [`SimulatedMv7`].
#[derive(Debug, Default)]
pub struct SimTransport {
    pub device: SimulatedMv7,
    outbox: VecDeque<Report>,
}

impl SimTransport {
    pub fn new(device: SimulatedMv7) -> Self {
        Self {
            device,
            outbox: VecDeque::new(),
        }
    }

    /// Queues an unsolicited touch-panel change.
    pub fn press_panel(&mut self, key: &str, value: &str) {
        let line = self.device.panel(key, value);
        self.outbox.push_back(encode_reply_line(&line));
    }
}

impl Transport for SimTransport {
    fn write_report(&mut self, report: &Report) -> io::Result<()> {
        let end = report.iter().position(|&b| b == 0).unwrap_or(report.len());
        let command = std::str::from_utf8(&report[..end])
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
        for line in self.device.handle(command) {
            self.outbox.push_back(encode_reply_line(&line));
        }
        Ok(())
    }

    fn read_report(&mut self, _timeout: Duration) -> io::Result<Option<Report>> {
        Ok(self.outbox.pop_front())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replays_every_transcript_exchange_verbatim() {
        let mut sim = SimulatedMv7::default();
        for (cmd, expected) in parse_transcript(MV7_TRANSCRIPT) {
            assert_eq!(sim.handle(&cmd), expected, "command {cmd:?}");
        }
    }

    #[test]
    fn writes_update_state_and_echo() {
        let mut sim = SimulatedMv7::default();
        assert_eq!(sim.handle("micMute on"), vec!["micMute=on"]);
        assert_eq!(sim.handle("micMute"), vec!["micMute=on"]);
        // Captured state is Auto Level, so gain is locked until Manual mode.
        assert_eq!(sim.handle("inputGain 30"), vec!["Locked"]);
        assert_eq!(sim.handle("dspMode 1"), vec!["dspMode=1"]);
        assert_eq!(sim.handle("inputGain 30"), vec!["inputGain=30dB"]);
        // Grid behaviour observed on hardware (pkg 1.2.19).
        assert_eq!(sim.handle("inputGain 26"), vec!["inputGain=25.50dB"]);
        assert_eq!(sim.handle("inputGain 26.9"), vec!["[Failed]"]);
        assert_eq!(sim.handle("inputGain 37"), vec!["inputGain=36dB"]);
        assert_eq!(sim.handle("volume -30"), vec!["volume=-20dB"]);
        assert_eq!(sim.handle("volume -5.5"), vec!["volume=-5dB"]);
        assert_eq!(sim.handle("dimMode maybe"), vec!["[Failed]"]);
        assert_eq!(sim.handle("bootDSP C"), vec!["dspBooted"]);
        assert_eq!(
            sim.handle("setBlock 31 00000002"),
            vec!["block 31 00000002"]
        );
        assert_eq!(
            sim.handle("setBlock 7E 00000001"),
            vec!["block 7E Not valid"]
        );
    }

    #[test]
    fn transport_round_trip() {
        use crate::protocol::{LineFramer, encode_command};
        let mut t = SimTransport::default();
        t.write_report(&encode_command("getSampleRate").unwrap())
            .unwrap();
        t.press_panel("micMute", "on");
        let mut framer = LineFramer::new();
        let mut lines = Vec::new();
        while let Some(r) = t.read_report(Duration::ZERO).unwrap() {
            lines.extend(framer.push_report(&r));
        }
        assert_eq!(
            lines,
            ["CurrentRate=44100", "outDepth=0", "inDepth=0", "micMute=on"]
        );
    }
}

/// [`crate::manager::Backend`] that "connects" simulated MV7s. Used by tests,
/// SwiftUI previews and the app's demo mode.
#[derive(Clone, Default)]
pub struct SimBackend {
    /// Paths currently "plugged in". Push or clear to simulate hot-plug.
    pub plugged: std::sync::Arc<std::sync::Mutex<Vec<String>>>,
}

impl SimBackend {
    /// A backend with one simulated mic already connected.
    pub fn with_one() -> Self {
        let b = Self::default();
        b.plugged.lock().expect("sim lock").push("sim-1".into());
        b
    }
}

impl crate::manager::Backend for SimBackend {
    fn scan(&mut self) -> Vec<String> {
        self.plugged.lock().expect("sim lock").clone()
    }

    fn open(&mut self, _path: &str) -> io::Result<Box<dyn Transport>> {
        Ok(Box::new(SimTransport::new(SimulatedMv7::default())))
    }
}
