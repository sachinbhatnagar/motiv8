//! UniFFI bridge exposing `motiv8-core` to the SwiftUI app.
//!
//! The app creates one [`Motiv8Core`], starts it with a [`CoreListener`], and
//! receives attach / change / detach callbacks on a background thread. Setters
//! block until the mic answers, so Swift calls them off the main actor.

use motiv8_core::device::{
    Compressor, Eq, Gain, Mode, MonitorMix, Mv7State, Position, Setting, Tone,
};
use motiv8_core::manager::{HidBackend, Manager, ManagerEvent};
use motiv8_core::protocol::DeviceError;
use motiv8_core::session::{Session, SessionError};
use motiv8_core::sim::SimBackend;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

uniffi::setup_scaffolding!();

/// Version of the Rust core, shown in About.
#[uniffi::export]
pub fn core_version() -> String {
    motiv8_core::VERSION.to_string()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPosition {
    Near,
    Far,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiTone {
    Dark,
    Natural,
    Bright,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiMode {
    Manual,
    AutoLevel {
        position: FfiPosition,
        tone: FfiTone,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiEq {
    Flat,
    HighPass,
    PresenceBoost,
    HighPassAndPresenceBoost,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiCompressor {
    Off,
    Light,
    Medium,
    Heavy,
}

/// Everything the UI shows about one mic. `None` means "not read yet".
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct DeviceSnapshot {
    pub serial: String,
    pub pkg_version: Option<String>,
    pub dsp_version: Option<String>,
    pub fw_version: Option<String>,
    pub interface_id: Option<String>,
    pub mic_mute: Option<bool>,
    /// Gain in 1.5 dB steps, 0..=24.
    pub gain_steps: Option<u8>,
    pub headphone_volume_db: Option<i16>,
    pub mode: Option<FfiMode>,
    pub panel_lock: Option<bool>,
    pub led_meter: Option<bool>,
    pub led_dim: Option<bool>,
    pub sample_rate: Option<u32>,
    pub rate_mismatch: Option<bool>,
    pub eq: Option<FfiEq>,
    pub compressor: Option<FfiCompressor>,
    pub limiter: Option<bool>,
    /// Monitor mix position 0..=26 (13 = centre).
    pub monitor_mix: Option<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq, uniffi::Enum)]
pub enum FfiSetting {
    MicMute { on: bool },
    GainSteps { steps: u8 },
    HeadphoneVolume { db: i16 },
    Mode { mode: FfiMode },
    PanelLock { on: bool },
    LedMeter { on: bool },
    LedDim { on: bool },
    Eq { eq: FfiEq },
    Compressor { compressor: FfiCompressor },
    Limiter { on: bool },
    MonitorMix { position: u8 },
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum FfiError {
    #[error("no mic with that serial is connected")]
    NotConnected,
    #[error("the mic refused because Auto Level controls this setting")]
    Locked,
    #[error("the mic rejected the command: {message}")]
    Rejected { message: String },
    #[error("the mic did not answer in time")]
    Timeout,
    #[error("the mic disconnected")]
    Disconnected,
    #[error("invalid value: {message}")]
    Invalid { message: String },
    #[error("{message}")]
    Io { message: String },
}

impl From<SessionError> for FfiError {
    fn from(e: SessionError) -> Self {
        match e {
            SessionError::Timeout => Self::Timeout,
            SessionError::Disconnected => Self::Disconnected,
            SessionError::Device(DeviceError::Locked) => Self::Locked,
            SessionError::Device(d) => Self::Rejected {
                message: format!("{d:?}"),
            },
            SessionError::Io(m) => Self::Io { message: m },
            SessionError::Protocol(p) => Self::Invalid {
                message: p.to_string(),
            },
        }
    }
}

/// Implemented in Swift. Called on a background thread.
#[uniffi::export(with_foreign)]
pub trait CoreListener: Send + Sync {
    fn attached(&self, device: DeviceSnapshot);
    fn changed(&self, device: DeviceSnapshot);
    fn detached(&self, serial: String);
}

#[derive(uniffi::Object)]
pub struct Motiv8Core {
    manager: Mutex<Option<Manager>>,
    sessions: Arc<Mutex<HashMap<String, Arc<Session>>>>,
}

impl Default for Motiv8Core {
    fn default() -> Self {
        Self {
            manager: Mutex::new(None),
            sessions: Arc::new(Mutex::new(HashMap::new())),
        }
    }
}

#[uniffi::export]
impl Motiv8Core {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    /// Starts hot-plug discovery. `simulated` uses one fake MV7 instead of USB.
    pub fn start(&self, listener: Arc<dyn CoreListener>, simulated: bool) -> Result<(), FfiError> {
        let sessions = Arc::clone(&self.sessions);
        let sink = Arc::new(move |event: ManagerEvent| match event {
            ManagerEvent::Attached { serial, session } => {
                let snap = snapshot(&serial, &session.state());
                sessions.lock().expect("sessions").insert(serial, session);
                listener.attached(snap);
            }
            ManagerEvent::Changed { serial, state } => listener.changed(snapshot(&serial, &state)),
            ManagerEvent::Detached { serial } => {
                sessions.lock().expect("sessions").remove(&serial);
                listener.detached(serial);
            }
        });
        let manager = if simulated {
            Manager::start(SimBackend::with_one(), Manager::DEFAULT_POLL, sink)
        } else {
            let backend = HidBackend::new().map_err(|e| FfiError::Io {
                message: e.to_string(),
            })?;
            Manager::start(backend, Manager::DEFAULT_POLL, sink)
        };
        *self.manager.lock().expect("manager") = Some(manager);
        Ok(())
    }

    /// Stops discovery and closes every mic.
    pub fn stop(&self) {
        self.manager.lock().expect("manager").take();
        self.sessions.lock().expect("sessions").clear();
    }

    /// Applies one setting. Blocks until the mic confirms (well under a second;
    /// two seconds after a mode change because of the mic's DSP reload).
    pub fn set(&self, serial: String, setting: FfiSetting) -> Result<(), FfiError> {
        let session = self.session(&serial)?;
        session.set(to_core(setting)?).map_err(Into::into)
    }

    /// Flashes the mic's LEDs.
    pub fn identify(&self, serial: String) -> Result<(), FfiError> {
        self.session(&serial)?.identify().map_err(Into::into)
    }

    /// Latest cached state, without talking to the mic.
    pub fn snapshot(&self, serial: String) -> Option<DeviceSnapshot> {
        let session = self.session(&serial).ok()?;
        Some(snapshot(&serial, &session.state()))
    }
}

impl Motiv8Core {
    fn session(&self, serial: &str) -> Result<Arc<Session>, FfiError> {
        self.sessions
            .lock()
            .expect("sessions")
            .get(serial)
            .cloned()
            .ok_or(FfiError::NotConnected)
    }
}

fn snapshot(serial: &str, s: &Mv7State) -> DeviceSnapshot {
    DeviceSnapshot {
        serial: serial.to_string(),
        pkg_version: s.pkg_version.clone(),
        dsp_version: s.dsp_version.clone(),
        fw_version: s.fw_version.clone(),
        interface_id: s.interface_id.clone(),
        mic_mute: s.mic_mute,
        gain_steps: s.input_gain.map(Gain::steps),
        headphone_volume_db: s.headphone_volume_db,
        mode: s.mode.map(mode_out),
        panel_lock: s.panel_lock,
        led_meter: s.led_meter,
        led_dim: s.led_dim,
        sample_rate: s.sample_rate,
        rate_mismatch: s.rate_mismatch,
        eq: s.eq.map(|e| match e {
            Eq::Flat => FfiEq::Flat,
            Eq::HighPass => FfiEq::HighPass,
            Eq::PresenceBoost => FfiEq::PresenceBoost,
            Eq::HighPassAndPresenceBoost => FfiEq::HighPassAndPresenceBoost,
        }),
        compressor: s.compressor.map(|c| match c {
            Compressor::Off => FfiCompressor::Off,
            Compressor::Light => FfiCompressor::Light,
            Compressor::Medium => FfiCompressor::Medium,
            Compressor::Heavy => FfiCompressor::Heavy,
        }),
        limiter: s.limiter,
        monitor_mix: s.monitor_mix.map(MonitorMix::position),
    }
}

fn mode_out(m: Mode) -> FfiMode {
    match m {
        Mode::Manual => FfiMode::Manual,
        Mode::AutoLevel { position, tone } => FfiMode::AutoLevel {
            position: match position {
                Position::Near => FfiPosition::Near,
                Position::Far => FfiPosition::Far,
            },
            tone: match tone {
                Tone::Dark => FfiTone::Dark,
                Tone::Natural => FfiTone::Natural,
                Tone::Bright => FfiTone::Bright,
            },
        },
    }
}

fn mode_in(m: FfiMode) -> Mode {
    match m {
        FfiMode::Manual => Mode::Manual,
        FfiMode::AutoLevel { position, tone } => Mode::AutoLevel {
            position: match position {
                FfiPosition::Near => Position::Near,
                FfiPosition::Far => Position::Far,
            },
            tone: match tone {
                FfiTone::Dark => Tone::Dark,
                FfiTone::Natural => Tone::Natural,
                FfiTone::Bright => Tone::Bright,
            },
        },
    }
}

fn to_core(s: FfiSetting) -> Result<Setting, FfiError> {
    let invalid = |m: &str| FfiError::Invalid {
        message: m.to_string(),
    };
    Ok(match s {
        FfiSetting::MicMute { on } => Setting::MicMute(on),
        FfiSetting::GainSteps { steps } => Setting::InputGain(
            Gain::from_steps(steps).ok_or_else(|| invalid("gain steps must be 0..=24"))?,
        ),
        FfiSetting::HeadphoneVolume { db } => {
            if !motiv8_core::device::HEADPHONE_VOLUME_DB.contains(&db) {
                return Err(invalid("headphone volume must be -20..=0 dB"));
            }
            Setting::HeadphoneVolumeDb(db)
        }
        FfiSetting::Mode { mode } => Setting::Mode(mode_in(mode)),
        FfiSetting::PanelLock { on } => Setting::PanelLock(on),
        FfiSetting::LedMeter { on } => Setting::LedMeter(on),
        FfiSetting::LedDim { on } => Setting::LedDim(on),
        FfiSetting::Eq { eq } => Setting::Eq(match eq {
            FfiEq::Flat => Eq::Flat,
            FfiEq::HighPass => Eq::HighPass,
            FfiEq::PresenceBoost => Eq::PresenceBoost,
            FfiEq::HighPassAndPresenceBoost => Eq::HighPassAndPresenceBoost,
        }),
        FfiSetting::Compressor { compressor } => Setting::Compressor(match compressor {
            FfiCompressor::Off => Compressor::Off,
            FfiCompressor::Light => Compressor::Light,
            FfiCompressor::Medium => Compressor::Medium,
            FfiCompressor::Heavy => Compressor::Heavy,
        }),
        FfiSetting::Limiter { on } => Setting::Limiter(on),
        FfiSetting::MonitorMix { position } => Setting::MonitorMix(
            MonitorMix::new(position).ok_or_else(|| invalid("mix must be 0..=26"))?,
        ),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;
    use std::time::Duration;

    struct Recorder(Mutex<mpsc::Sender<String>>);
    impl CoreListener for Recorder {
        fn attached(&self, d: DeviceSnapshot) {
            let _ = self
                .0
                .lock()
                .unwrap()
                .send(format!("attached {}", d.serial));
        }
        fn changed(&self, d: DeviceSnapshot) {
            let _ = self
                .0
                .lock()
                .unwrap()
                .send(format!("changed {:?}", d.mic_mute));
        }
        fn detached(&self, s: String) {
            let _ = self.0.lock().unwrap().send(format!("detached {s}"));
        }
    }

    #[test]
    fn simulated_core_attaches_and_applies_settings() {
        let (tx, rx) = mpsc::channel();
        let core = Motiv8Core::new();
        core.start(Arc::new(Recorder(Mutex::new(tx))), true)
            .unwrap();
        let first = rx.recv_timeout(Duration::from_secs(10)).unwrap();
        assert_eq!(first, "attached 0000000000000000");
        let serial = "0000000000000000".to_string();
        core.set(serial.clone(), FfiSetting::MicMute { on: true })
            .unwrap();
        assert_eq!(core.snapshot(serial.clone()).unwrap().mic_mute, Some(true));
        assert!(matches!(
            core.set(serial.clone(), FfiSetting::GainSteps { steps: 20 }),
            Err(FfiError::Locked)
        ));
        assert!(matches!(
            core.set("nope".into(), FfiSetting::LedDim { on: true }),
            Err(FfiError::NotConnected)
        ));
        core.stop();
    }
}
