//! UniFFI bridge exposing `motiv8-core` to the SwiftUI app.
//!
//! The app creates one [`Motiv8Core`], starts it with a [`CoreListener`], and
//! receives attach / change / detach callbacks on a background thread. Setters
//! block until the mic answers, so Swift calls them off the main actor.

use motiv8_core::device::{
    Compressor, Eq, Gain, Mode, MonitorMix, Mv7State, Position, Setting, Tone,
};
use motiv8_core::manager::{HidBackend, Manager, ManagerEvent};
use motiv8_core::presets::{AppRef, NoiseLevel, PresetError, Scene, SceneStore};
use motiv8_core::protocol::DeviceError;
use motiv8_core::session::{Session, SessionError};
use motiv8_core::sim::SimBackend;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

uniffi::setup_scaffolding!();

pub mod denoise;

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

/// Noise cancellation strength for Motiv8 Mic.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiNoise {
    Off,
    Light,
    Medium,
    Strong,
    /// 0 to 40 dB, set on a slider.
    Custom {
        db: u8,
    },
}

/// DeepFilterNet attenuation limit for a level, in dB (0 = untouched).
#[uniffi::export]
pub fn noise_attenuation_db(level: FfiNoise) -> f32 {
    noise_in(level).attenuation_db()
}

fn noise_in(n: FfiNoise) -> NoiseLevel {
    match n {
        FfiNoise::Off => NoiseLevel::Off,
        FfiNoise::Light => NoiseLevel::Light,
        FfiNoise::Medium => NoiseLevel::Medium,
        FfiNoise::Strong => NoiseLevel::Strong,
        FfiNoise::Custom { db } => NoiseLevel::Custom(db),
    }
}

fn noise_out(n: NoiseLevel) -> FfiNoise {
    match n {
        NoiseLevel::Off => FfiNoise::Off,
        NoiseLevel::Light => FfiNoise::Light,
        NoiseLevel::Medium => FfiNoise::Medium,
        NoiseLevel::Strong => FfiNoise::Strong,
        NoiseLevel::Custom(db) => FfiNoise::Custom { db },
    }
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

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiAppRef {
    pub bundle_id: String,
    pub name: String,
    pub enabled: bool,
}

/// A saved scene. An empty `id` asks `save_scene` to create a new one.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiScene {
    pub id: String,
    pub name: String,
    pub mode: FfiMode,
    pub gain_steps: Option<u8>,
    pub eq: Option<FfiEq>,
    pub compressor: Option<FfiCompressor>,
    pub limiter: Option<bool>,
    pub monitor_mix: u8,
    pub headphone_volume_db: Option<i16>,
    pub apps: Vec<FfiAppRef>,
    pub noise: FfiNoise,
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
    #[error("{message}")]
    Scenes { message: String },
}

impl From<PresetError> for FfiError {
    fn from(e: PresetError) -> Self {
        Self::Scenes {
            message: e.to_string(),
        }
    }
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
    scene_store: Mutex<Option<SceneStore>>,
}

impl Default for Motiv8Core {
    fn default() -> Self {
        Self {
            manager: Mutex::new(None),
            sessions: Arc::new(Mutex::new(HashMap::new())),
            scene_store: Mutex::new(None),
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

    /// Opens (or creates, with the built-ins) the scene store in `dir`.
    pub fn open_scenes(&self, dir: String) -> Result<Vec<FfiScene>, FfiError> {
        let store = SceneStore::open(dir)?;
        let list = store.list().iter().map(scene_out).collect();
        *self.scene_store.lock().expect("scenes") = Some(store);
        Ok(list)
    }

    pub fn scenes(&self) -> Vec<FfiScene> {
        self.with_scenes(|s| Ok(s.list().iter().map(scene_out).collect()))
            .unwrap_or_default()
    }

    /// Inserts or updates a scene; returns it with its final id and trimmed name.
    pub fn save_scene(&self, scene: FfiScene) -> Result<FfiScene, FfiError> {
        let core_scene = scene_in(scene);
        self.with_scenes(|s| Ok(scene_out(&s.save(core_scene)?)))
    }

    pub fn delete_scene(&self, id: String) -> Result<(), FfiError> {
        self.with_scenes(|s| Ok(s.delete(&id)?))
    }

    /// What the mic is doing now, as an unsaved scene (empty id).
    pub fn capture_scene(&self, serial: String, name: String) -> Result<FfiScene, FfiError> {
        let state = self.session(&serial)?.state();
        let mut scene = scene_out(&Scene::capture(&name, &state));
        scene.id.clear();
        Ok(scene)
    }

    /// Applies a saved scene, in order. Blocks (a mode change takes ~2 s).
    pub fn apply_scene(&self, serial: String, id: String) -> Result<(), FfiError> {
        let scene = self.with_scenes(|s| {
            s.get(&id)
                .cloned()
                .ok_or(PresetError::NotFound(id.clone()).into())
        })?;
        let session = self.session(&serial)?;
        scene.apply(&session).map_err(Into::into)
    }

    /// Id of the enabled scene whose automation rule names this app, if any.
    pub fn scene_for_app(&self, bundle_id: String) -> Option<String> {
        self.with_scenes(|s| Ok(Scene::for_app(s.list(), &bundle_id).map(|sc| sc.id.clone())))
            .ok()
            .flatten()
    }

    /// Id of the saved scene the mic currently matches, if any.
    pub fn active_scene_id(&self, serial: String) -> Option<String> {
        let state = self.session(&serial).ok()?.state();
        self.with_scenes(|s| {
            Ok(s.list()
                .iter()
                .find(|sc| sc.matches(&state))
                .map(|sc| sc.id.clone()))
        })
        .ok()
        .flatten()
    }

    pub fn export_scene(&self, id: String, path: String) -> Result<(), FfiError> {
        self.with_scenes(|s| Ok(s.export(&id, &path)?))
    }

    /// Imports a `.motiv8scene` file; returns the scenes added.
    pub fn import_scenes(&self, path: String) -> Result<Vec<FfiScene>, FfiError> {
        self.with_scenes(|s| Ok(s.import(&path)?.iter().map(scene_out).collect()))
    }

    /// Latest cached state, without talking to the mic.
    pub fn snapshot(&self, serial: String) -> Option<DeviceSnapshot> {
        let session = self.session(&serial).ok()?;
        Some(snapshot(&serial, &session.state()))
    }
}

impl Motiv8Core {
    fn with_scenes<T>(
        &self,
        f: impl FnOnce(&mut SceneStore) -> Result<T, FfiError>,
    ) -> Result<T, FfiError> {
        let mut guard = self.scene_store.lock().expect("scenes");
        let store = guard.as_mut().ok_or(FfiError::Scenes {
            message: "scenes are not open".into(),
        })?;
        f(store)
    }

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

fn eq_out(e: Eq) -> FfiEq {
    match e {
        Eq::Flat => FfiEq::Flat,
        Eq::HighPass => FfiEq::HighPass,
        Eq::PresenceBoost => FfiEq::PresenceBoost,
        Eq::HighPassAndPresenceBoost => FfiEq::HighPassAndPresenceBoost,
    }
}

fn eq_in(e: FfiEq) -> Eq {
    match e {
        FfiEq::Flat => Eq::Flat,
        FfiEq::HighPass => Eq::HighPass,
        FfiEq::PresenceBoost => Eq::PresenceBoost,
        FfiEq::HighPassAndPresenceBoost => Eq::HighPassAndPresenceBoost,
    }
}

fn comp_out(c: Compressor) -> FfiCompressor {
    match c {
        Compressor::Off => FfiCompressor::Off,
        Compressor::Light => FfiCompressor::Light,
        Compressor::Medium => FfiCompressor::Medium,
        Compressor::Heavy => FfiCompressor::Heavy,
    }
}

fn comp_in(c: FfiCompressor) -> Compressor {
    match c {
        FfiCompressor::Off => Compressor::Off,
        FfiCompressor::Light => Compressor::Light,
        FfiCompressor::Medium => Compressor::Medium,
        FfiCompressor::Heavy => Compressor::Heavy,
    }
}

fn scene_out(s: &Scene) -> FfiScene {
    FfiScene {
        id: s.id.clone(),
        name: s.name.clone(),
        mode: mode_out(s.mode),
        gain_steps: s.gain_steps,
        eq: s.eq.map(eq_out),
        compressor: s.compressor.map(comp_out),
        limiter: s.limiter,
        monitor_mix: s.monitor_mix,
        headphone_volume_db: s.headphone_volume_db,
        apps: s
            .apps
            .iter()
            .map(|a| FfiAppRef {
                bundle_id: a.bundle_id.clone(),
                name: a.name.clone(),
                enabled: a.enabled,
            })
            .collect(),
        noise: noise_out(s.noise_level()),
    }
}

fn scene_in(s: FfiScene) -> Scene {
    Scene {
        id: s.id,
        name: s.name,
        mode: mode_in(s.mode),
        gain_steps: s.gain_steps,
        eq: s.eq.map(eq_in),
        compressor: s.compressor.map(comp_in),
        limiter: s.limiter,
        monitor_mix: s.monitor_mix,
        headphone_volume_db: s.headphone_volume_db,
        apps: s
            .apps
            .into_iter()
            .map(|a| AppRef {
                bundle_id: a.bundle_id,
                name: a.name,
                enabled: a.enabled,
            })
            .collect(),
        noise: Some(noise_in(s.noise)),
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

    #[test]
    fn scenes_round_trip_through_the_bridge() {
        let dir =
            std::env::temp_dir().join(format!("motiv8-ffi-{}", motiv8_core::presets::new_id()));
        let core = Motiv8Core::new();
        let seeded = core.open_scenes(dir.to_string_lossy().into()).unwrap();
        assert_eq!(seeded.len(), 5);
        let mut mine = seeded[0].clone();
        mine.id.clear();
        mine.name = " Late show ".into();
        let saved = core.save_scene(mine).unwrap();
        assert_eq!(saved.name, "Late show");
        assert_eq!(core.scenes().len(), 6);
        let file = dir.join("late.motiv8scene");
        core.export_scene(saved.id.clone(), file.to_string_lossy().into())
            .unwrap();
        let added = core.import_scenes(file.to_string_lossy().into()).unwrap();
        assert_eq!(added[0].name, "Late show 2");
        core.delete_scene(saved.id).unwrap();
        assert_eq!(core.scenes().len(), 6);
    }
}

/// Parses a human setting (`"mute"`, `"on"`), shared with the CLI and URLs.
#[uniffi::export]
pub fn parse_setting(name: String, value: String) -> Result<FfiSetting, FfiError> {
    let setting = motiv8_core::device::parse_setting(&name, &value)
        .map_err(|message| FfiError::Invalid { message })?;
    Ok(match setting {
        Setting::MicMute(on) => FfiSetting::MicMute { on },
        Setting::InputGain(g) => FfiSetting::GainSteps { steps: g.steps() },
        Setting::HeadphoneVolumeDb(db) => FfiSetting::HeadphoneVolume { db },
        Setting::Mode(m) => FfiSetting::Mode { mode: mode_out(m) },
        Setting::PanelLock(on) => FfiSetting::PanelLock { on },
        Setting::LedMeter(on) => FfiSetting::LedMeter { on },
        Setting::LedDim(on) => FfiSetting::LedDim { on },
        Setting::Eq(e) => FfiSetting::Eq { eq: eq_out(e) },
        Setting::Compressor(c) => FfiSetting::Compressor {
            compressor: comp_out(c),
        },
        Setting::Limiter(on) => FfiSetting::Limiter { on },
        Setting::MonitorMix(m) => FfiSetting::MonitorMix {
            position: m.position(),
        },
    })
}

#[cfg(test)]
mod parse_tests {
    use super::*;

    #[test]
    fn parses_like_the_cli() {
        assert_eq!(
            parse_setting("mute".into(), "on".into()).unwrap(),
            FfiSetting::MicMute { on: true }
        );
        assert_eq!(
            parse_setting("gain".into(), "30".into()).unwrap(),
            FfiSetting::GainSteps { steps: 20 }
        );
        assert!(matches!(
            parse_setting("mix".into(), "99".into()),
            Err(FfiError::Invalid { .. })
        ));
    }
}
