//! Typed MV7 settings, their wire encodings and the cached device state.
//!
//! Block IDs and hex encodings come from MOTIV's MV7 table and were confirmed
//! against a live device (pkg 1.2.19). See the RE doc section 6b.

use crate::protocol::{BlockData, Reply, parse_db};
use std::collections::BTreeMap;

/// DSP block IDs used by the MV7.
pub mod block {
    pub const COMPRESSOR: u8 = 0x19;
    pub const LIMITER: u8 = 0x1F;
    pub const EQ: u8 = 0x31;
    pub const MONITOR_MIX: u8 = 0x22;
    pub const DSP_BYPASS: u8 = 0x99;
    pub const DEESS_BYPASS: u8 = 0x02;
    pub const BASS_TAME_BYPASS: u8 = 0x03;
    pub const DEESS_SELECT: u8 = 0x32;
    pub const BASS_TAME_SELECT: u8 = 0x33;
    pub const DYNAMICS_EQ_SELECT: u8 = 0x34;
    pub const ALC: u8 = 0x21;

    /// Blocks read during a full state refresh (MOTIV's non-ignored set).
    pub const REFRESH: [u8; 10] = [
        COMPRESSOR,
        LIMITER,
        EQ,
        MONITOR_MIX,
        DSP_BYPASS,
        DEESS_BYPASS,
        BASS_TAME_BYPASS,
        DEESS_SELECT,
        BASS_TAME_SELECT,
        DYNAMICS_EQ_SELECT,
    ];
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Position {
    Near,
    Far,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Tone {
    Dark,
    Natural,
    Bright,
}

/// `dspMode`: 1 is Manual, 2..=7 are Auto Level position x tone.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Mode {
    Manual,
    AutoLevel { position: Position, tone: Tone },
}

impl Mode {
    pub fn from_dsp_mode(value: u8) -> Option<Self> {
        use Position::*;
        use Tone::*;
        let auto = |position, tone| Some(Mode::AutoLevel { position, tone });
        match value {
            1 => Some(Mode::Manual),
            2 => auto(Near, Natural),
            3 => auto(Near, Dark),
            4 => auto(Near, Bright),
            5 => auto(Far, Natural),
            6 => auto(Far, Dark),
            7 => auto(Far, Bright),
            _ => None,
        }
    }

    pub fn to_dsp_mode(self) -> u8 {
        use Position::*;
        use Tone::*;
        match self {
            Mode::Manual => 1,
            Mode::AutoLevel {
                position: Near,
                tone: Natural,
            } => 2,
            Mode::AutoLevel {
                position: Near,
                tone: Dark,
            } => 3,
            Mode::AutoLevel {
                position: Near,
                tone: Bright,
            } => 4,
            Mode::AutoLevel {
                position: Far,
                tone: Natural,
            } => 5,
            Mode::AutoLevel {
                position: Far,
                tone: Dark,
            } => 6,
            Mode::AutoLevel {
                position: Far,
                tone: Bright,
            } => 7,
        }
    }
}

/// Manual-mode EQ (block 0x31). Only applied by the device in Manual mode.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Eq {
    Flat,
    HighPass,
    PresenceBoost,
    HighPassAndPresenceBoost,
}

/// Manual-mode compressor (block 0x19).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Compressor {
    Off,
    Light,
    Medium,
    Heavy,
}

macro_rules! index_enum {
    ($ty:ty, [$($variant:expr),+ $(,)?]) => {
        impl $ty {
            const ALL: &'static [$ty] = &[$($variant),+];
            pub fn from_index(i: u32) -> Option<Self> { Self::ALL.get(i as usize).copied() }
            pub fn index(self) -> u32 { Self::ALL.iter().position(|v| *v == self).unwrap() as u32 }
            /// 8-hex-digit block payload, e.g. `00000002`.
            pub fn to_hex(self) -> String { format!("{:08X}", self.index()) }
            pub fn from_hex(hex: &str) -> Option<Self> { u32::from_str_radix(hex, 16).ok().and_then(Self::from_index) }
        }
    };
}
index_enum!(
    Eq,
    [
        Eq::Flat,
        Eq::HighPass,
        Eq::PresenceBoost,
        Eq::HighPassAndPresenceBoost
    ]
);
index_enum!(
    Compressor,
    [
        Compressor::Off,
        Compressor::Light,
        Compressor::Medium,
        Compressor::Heavy
    ]
);

/// Two-word "on/off" encoding used by the bypass blocks (0x99, 0x02, 0x03).
pub const SWITCH_FIRST: &str = "0080000000000000";
pub const SWITCH_SECOND: &str = "0000000000800000";

/// Monitor mix slider position, 0 (all mic) ..= 26 (all playback); 13 is the midpoint.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct MonitorMix(u8);

/// Each word packs two 32-bit linear gains (first: playback, second: mic) in
/// roughly 3 dB steps. Positions 0 and 1 are identical on the device.
const MONITOR_MIX_WORDS: [&str; 27] = [
    "000020C5004026E7",
    "000020C5004026E7",
    "00004161004026E7",
    "00008274004026E7",
    "00010449004026E7",
    "00020756004026E7",
    "00040C37004026E7",
    "0005B7B1004026E7",
    "00081385004026E7",
    "000B6873004026E7",
    "00101D3F004026E7",
    "00144961004026E7",
    "00198A13004026E7",
    "002026F3004026E7",
    "002026F30032F52D",
    "002026F300287A27",
    "002026F3002026F3",
    "002026F30016C311",
    "002026F300101D3F",
    "002026F3000B6873",
    "002026F300081385",
    "002026F300040C37",
    "002026F300020756",
    "002026F300010449",
    "002026F300008274",
    "002026F300004161",
    "002026F3000020C5",
];

impl MonitorMix {
    pub const MAX: u8 = 26;
    pub const MIDPOINT: MonitorMix = MonitorMix(13);

    pub fn new(position: u8) -> Option<Self> {
        (position <= Self::MAX).then_some(Self(position))
    }
    pub fn position(self) -> u8 {
        self.0
    }
    pub fn to_hex(self) -> &'static str {
        MONITOR_MIX_WORDS[self.0 as usize]
    }
    /// Decodes a block 0x22 word. Ambiguous words resolve to the lowest position.
    pub fn from_hex(hex: &str) -> Option<Self> {
        MONITOR_MIX_WORDS
            .iter()
            .position(|w| w.eq_ignore_ascii_case(hex))
            .map(|p| Self(p as u8))
    }
}

/// Last known device state. `None` means "not read yet".
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Mv7State {
    pub pkg_version: Option<String>,
    pub dsp_version: Option<String>,
    pub fw_version: Option<String>,
    pub serial: Option<String>,
    pub interface_id: Option<String>,
    pub mic_mute: Option<bool>,
    pub input_gain_db: Option<i16>,
    pub headphone_volume_db: Option<i16>,
    pub mode: Option<Mode>,
    pub panel_lock: Option<bool>,
    pub led_meter: Option<bool>,
    pub led_dim: Option<bool>,
    pub sample_rate: Option<u32>,
    pub rate_mismatch: Option<bool>,
    pub eq: Option<Eq>,
    pub compressor: Option<Compressor>,
    pub limiter: Option<bool>,
    pub monitor_mix: Option<MonitorMix>,
    /// Raw payload of every block read, including ones without a typed field.
    pub blocks: BTreeMap<u8, String>,
}

fn on_off(value: &str) -> Option<bool> {
    match value {
        "on" => Some(true),
        "off" => Some(false),
        _ => None,
    }
}

impl Mv7State {
    /// Folds one reply (response or unsolicited push) into the cache.
    /// Returns true if anything changed.
    pub fn apply(&mut self, reply: &Reply) -> bool {
        let before = self.clone();
        match reply {
            Reply::Value { key, value } => {
                let v = value.as_str();
                match key.as_str() {
                    "pkgVersion" => self.pkg_version = Some(v.into()),
                    "dspVersion" => self.dsp_version = Some(v.into()),
                    "fwVersion" => self.fw_version = Some(v.into()),
                    "serialNum" => self.serial = Some(v.into()),
                    "interfaceId" => {
                        self.interface_id = Some(if v == "1" { "0.0.1".into() } else { v.into() })
                    }
                    "micMute" => self.mic_mute = on_off(v).or(self.mic_mute),
                    "lock" => self.panel_lock = on_off(v).or(self.panel_lock),
                    "meterMode" => self.led_meter = on_off(v).or(self.led_meter),
                    "dimMode" => self.led_dim = on_off(v).or(self.led_dim),
                    "rateMismatch" => self.rate_mismatch = on_off(v).or(self.rate_mismatch),
                    "inputGain" => self.input_gain_db = parse_db(v).or(self.input_gain_db),
                    "volume" => self.headphone_volume_db = parse_db(v).or(self.headphone_volume_db),
                    "dspMode" => {
                        self.mode = v.parse().ok().and_then(Mode::from_dsp_mode).or(self.mode)
                    }
                    "CurrentRate" => self.sample_rate = v.parse().ok().or(self.sample_rate),
                    _ => {}
                }
            }
            Reply::Block {
                id,
                data: BlockData::Hex(hex),
            } => {
                self.blocks.insert(*id, hex.clone());
                match *id {
                    block::EQ => self.eq = Eq::from_hex(hex).or(self.eq),
                    block::COMPRESSOR => {
                        self.compressor = Compressor::from_hex(hex).or(self.compressor)
                    }
                    block::LIMITER => self.limiter = Some(hex.trim_start_matches('0') == "1"),
                    block::MONITOR_MIX => {
                        self.monitor_mix = MonitorMix::from_hex(hex).or(self.monitor_mix)
                    }
                    _ => {}
                }
            }
            _ => {}
        }
        *self != before
    }

    /// True when the device runs in Manual mode, where EQ/compressor/limiter apply.
    pub fn dynamics_editable(&self) -> bool {
        self.mode == Some(Mode::Manual)
    }
}

/// A setting change, translated into the exact command text the device expects.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Setting {
    MicMute(bool),
    InputGainDb(i16),
    HeadphoneVolumeDb(i16),
    Mode(Mode),
    PanelLock(bool),
    LedMeter(bool),
    LedDim(bool),
    Eq(Eq),
    Compressor(Compressor),
    Limiter(bool),
    MonitorMix(MonitorMix),
}

impl Setting {
    pub fn command(&self) -> String {
        let oo = |b: bool| if b { "on" } else { "off" };
        match *self {
            Setting::MicMute(b) => format!("micMute {}", oo(b)),
            Setting::InputGainDb(db) => format!("inputGain {db}"),
            Setting::HeadphoneVolumeDb(db) => format!("volume {db}"),
            Setting::Mode(m) => format!("dspMode {}", m.to_dsp_mode()),
            Setting::PanelLock(b) => format!("lock {}", oo(b)),
            Setting::LedMeter(b) => format!("meterMode {}", oo(b)),
            Setting::LedDim(b) => format!("dimMode {}", oo(b)),
            Setting::Eq(e) => format!("setBlock {:02X} {}", block::EQ, e.to_hex()),
            Setting::Compressor(c) => format!("setBlock {:02X} {}", block::COMPRESSOR, c.to_hex()),
            Setting::Limiter(b) => format!("setBlock {:02X} {:08X}", block::LIMITER, b as u8),
            Setting::MonitorMix(m) => format!("setBlock {:02X} {}", block::MONITOR_MIX, m.to_hex()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::parse_line;

    #[test]
    fn dsp_mode_round_trips() {
        for v in 1..=7 {
            assert_eq!(Mode::from_dsp_mode(v).unwrap().to_dsp_mode(), v);
        }
        assert_eq!(Mode::from_dsp_mode(0), None);
        assert_eq!(
            Mode::from_dsp_mode(5),
            Some(Mode::AutoLevel {
                position: Position::Far,
                tone: Tone::Natural
            })
        );
    }

    #[test]
    fn monitor_mix_words() {
        assert_eq!(MonitorMix::MIDPOINT.to_hex(), "002026F3004026E7");
        assert_eq!(
            MonitorMix::from_hex("002026f3002026f3"),
            MonitorMix::new(16)
        );
        assert_eq!(MonitorMix::from_hex("000020C5004026E7"), MonitorMix::new(0));
        assert_eq!(MonitorMix::new(27), None);
    }

    #[test]
    fn setting_commands_match_motiv() {
        assert_eq!(Setting::MicMute(true).command(), "micMute on");
        assert_eq!(Setting::InputGainDb(30).command(), "inputGain 30");
        assert_eq!(
            Setting::Eq(Eq::PresenceBoost).command(),
            "setBlock 31 00000002"
        );
        assert_eq!(Setting::Limiter(true).command(), "setBlock 1F 00000001");
        assert_eq!(
            Setting::Compressor(Compressor::Heavy).command(),
            "setBlock 19 00000003"
        );
        assert_eq!(
            Setting::MonitorMix(MonitorMix::MIDPOINT).command(),
            "setBlock 22 002026F3004026E7"
        );
        let far_dark = Mode::AutoLevel {
            position: Position::Far,
            tone: Tone::Dark,
        };
        assert_eq!(Setting::Mode(far_dark).command(), "dspMode 6");
    }

    #[test]
    fn state_applies_replies_and_reports_changes() {
        let mut s = Mv7State::default();
        assert!(s.apply(&parse_line("micMute=off")));
        assert!(!s.apply(&parse_line("micMute=off")));
        s.apply(&parse_line("inputGain=27dB"));
        s.apply(&parse_line("block 1F 00000001"));
        s.apply(&parse_line("block 22 002026F3004026E7"));
        s.apply(&parse_line("dspMode=1"));
        assert_eq!(s.mic_mute, Some(false));
        assert_eq!(s.input_gain_db, Some(27));
        assert_eq!(s.limiter, Some(true));
        assert_eq!(s.monitor_mix, Some(MonitorMix::MIDPOINT));
        assert!(s.dynamics_editable());
    }
}
