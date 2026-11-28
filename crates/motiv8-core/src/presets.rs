//! Scenes: named, complete sound setups stored as JSON on disk.
//!
//! One file (`scenes.json`) holds every scene. A single scene can be exported
//! as a `.motiv8scene` file (same format, one entry) and imported elsewhere.
//! Writes are atomic (temp file + rename) so a crash never leaves half a file.

use crate::device::{
    Compressor, Eq, Gain, HEADPHONE_VOLUME_DB, Mode, MonitorMix, Mv7State, Position, Setting, Tone,
};
use crate::session::{Session, SessionError};
use serde::{Deserialize, Serialize};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};
use thiserror::Error;

/// File format marker and version, checked on load and import.
pub const FORMAT: &str = "motiv8-scenes";
pub const VERSION: u32 = 1;
pub const MAX_NAME_LEN: usize = 32;

/// An app that switches to a scene when it comes to the front (Phase 6).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AppRef {
    pub bundle_id: String,
    pub name: String,
    /// Rules can be paused without losing them.
    #[serde(default = "default_true")]
    pub enabled: bool,
}

fn default_true() -> bool {
    true
}

/// Noise cancellation strength for the "Motiv8 Mic" virtual input. Not a mic
/// setting: the app applies it to its own DeepFilterNet pipeline.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum NoiseLevel {
    #[default]
    Off,
    Light,
    Medium,
    Strong,
    /// Attenuation limit chosen on a slider, 0 to `MAX_CUSTOM_NOISE_DB`.
    Custom(u8),
}

/// Top of the Custom slider. Beyond ~40 dB the model starts to damage the voice.
pub const MAX_CUSTOM_NOISE_DB: u8 = 40;

impl NoiseLevel {
    /// DeepFilterNet attenuation limit in dB (0 = pass through untouched).
    pub fn attenuation_db(self) -> f32 {
        match self {
            NoiseLevel::Off => 0.0,
            NoiseLevel::Light => 12.0,
            NoiseLevel::Medium => 24.0,
            // Unlimited (100 dB) starts to eat into the voice; 36 dB keeps it natural.
            NoiseLevel::Strong => 36.0,
            NoiseLevel::Custom(db) => db.min(MAX_CUSTOM_NOISE_DB) as f32,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Scene {
    pub id: String,
    pub name: String,
    pub mode: Mode,
    /// Manual-mode settings; ignored by the mic in Auto Level.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub gain_steps: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub eq: Option<Eq>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub compressor: Option<Compressor>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub limiter: Option<bool>,
    pub monitor_mix: u8,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub headphone_volume_db: Option<i16>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub apps: Vec<AppRef>,
    /// Noise cancellation for Motiv8 Mic. Missing in files written before it
    /// existed; built-ins then take their default on load (see `SceneStore::open`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub noise: Option<NoiseLevel>,
}

#[derive(Debug, Error)]
pub enum PresetError {
    #[error("couldn't read or write scenes: {0}")]
    Io(#[from] io::Error),
    #[error("not a Motiv8 scene file: {0}")]
    Format(String),
    #[error("invalid scene \"{name}\": {reason}")]
    Invalid { name: String, reason: String },
    #[error("no scene with id {0}")]
    NotFound(String),
}

impl Scene {
    /// Effective noise cancellation (unset means Off).
    pub fn noise_level(&self) -> NoiseLevel {
        self.noise.unwrap_or_default()
    }

    /// Settings in the order the mic needs them: mode first (it reloads its
    /// DSP), then Manual-only values, then monitoring.
    pub fn settings(&self) -> Vec<Setting> {
        let mut out = vec![Setting::Mode(self.mode)];
        if self.mode == Mode::Manual {
            if let Some(g) = self.gain_steps.and_then(Gain::from_steps) {
                out.push(Setting::InputGain(g));
            }
            if let Some(e) = self.eq {
                out.push(Setting::Eq(e));
            }
            if let Some(c) = self.compressor {
                out.push(Setting::Compressor(c));
            }
            if let Some(l) = self.limiter {
                out.push(Setting::Limiter(l));
            }
        }
        if let Some(m) = MonitorMix::new(self.monitor_mix) {
            out.push(Setting::MonitorMix(m));
        }
        if let Some(v) = self.headphone_volume_db {
            out.push(Setting::HeadphoneVolumeDb(v));
        }
        out
    }

    /// Whether the mic currently sounds like this scene. Only fields the
    /// scene defines are compared; Manual-only fields only in Manual mode.
    pub fn matches(&self, s: &Mv7State) -> bool {
        if s.mode != Some(self.mode)
            || s.monitor_mix.map(MonitorMix::position) != Some(self.monitor_mix)
        {
            return false;
        }
        if let Some(v) = self.headphone_volume_db {
            if s.headphone_volume_db != Some(v) {
                return false;
            }
        }
        if self.mode == Mode::Manual {
            let gain_ok = self
                .gain_steps
                .is_none_or(|g| s.input_gain.map(Gain::steps) == Some(g));
            let eq_ok = self.eq.is_none_or(|e| s.eq == Some(e));
            let comp_ok = self.compressor.is_none_or(|c| s.compressor == Some(c));
            let lim_ok = self.limiter.is_none_or(|l| s.limiter == Some(l));
            return gain_ok && eq_ok && comp_ok && lim_ok;
        }
        true
    }

    /// Snapshot of what the mic is doing right now, as a new scene.
    pub fn capture(name: &str, s: &Mv7State) -> Self {
        let manual = s.mode == Some(Mode::Manual);
        Scene {
            id: new_id(),
            name: name.to_string(),
            mode: s.mode.unwrap_or(Mode::Manual),
            gain_steps: if manual {
                s.input_gain.map(Gain::steps)
            } else {
                None
            },
            eq: if manual { s.eq } else { None },
            compressor: if manual { s.compressor } else { None },
            limiter: if manual { s.limiter } else { None },
            monitor_mix: s.monitor_mix.map(MonitorMix::position).unwrap_or(13),
            headphone_volume_db: s.headphone_volume_db,
            apps: Vec::new(),
            noise: None,
        }
    }

    /// Rejects values the mic can't take and names that would break the UI.
    /// The enabled scene that should follow an app coming to the front.
    pub fn for_app<'a>(scenes: &'a [Scene], bundle_id: &str) -> Option<&'a Scene> {
        scenes
            .iter()
            .find(|s| s.apps.iter().any(|a| a.enabled && a.bundle_id == bundle_id))
    }

    pub fn validate(&self) -> Result<(), PresetError> {
        let bad = |reason: &str| PresetError::Invalid {
            name: self.name.clone(),
            reason: reason.into(),
        };
        let trimmed = self.name.trim();
        if trimmed.is_empty() {
            return Err(bad("name is empty"));
        }
        if trimmed.chars().count() > MAX_NAME_LEN {
            return Err(bad("name is longer than 32 characters"));
        }
        if self
            .gain_steps
            .is_some_and(|g| Gain::from_steps(g).is_none())
        {
            return Err(bad("gain must be 0-36 dB"));
        }
        if matches!(self.noise, Some(NoiseLevel::Custom(db)) if db > MAX_CUSTOM_NOISE_DB) {
            return Err(bad("noise cancellation must be 0-40 dB"));
        }
        if MonitorMix::new(self.monitor_mix).is_none() {
            return Err(bad("monitor mix must be 0-26"));
        }
        if self
            .headphone_volume_db
            .is_some_and(|v| !HEADPHONE_VOLUME_DB.contains(&v))
        {
            return Err(bad("headphone volume must be -20 to 0 dB"));
        }
        Ok(())
    }

    /// Applies the scene to a connected mic, in order, stopping at the first refusal.
    pub fn apply(&self, session: &Session) -> Result<(), SessionError> {
        self.settings().into_iter().try_for_each(|s| session.set(s))
    }
}

/// Unique, sortable id; good enough for a single user's scene list.
pub fn new_id() -> String {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    format!("scene-{nanos:x}")
}

/// Scenes every new install starts with. Values tuned in docs/02-motiv8-plan.md.
pub fn built_in() -> Vec<Scene> {
    let auto = |position, tone| Mode::AutoLevel { position, tone };
    let scene = |id: &str, name: &str, mode, mix| Scene {
        id: id.into(),
        name: name.into(),
        mode,
        gain_steps: None,
        eq: None,
        compressor: None,
        limiter: None,
        monitor_mix: mix,
        headphone_volume_db: None,
        apps: Vec::new(),
        noise: None,
    };
    let app = |bundle_id: &str, name: &str| AppRef {
        bundle_id: bundle_id.into(),
        name: name.into(),
        enabled: true,
    };
    vec![
        Scene {
            eq: Some(Eq::PresenceBoost),
            compressor: Some(Compressor::Medium),
            limiter: Some(true),
            noise: Some(NoiseLevel::Light),
            ..scene("podcast", "Podcast", Mode::Manual, 13)
        },
        Scene {
            apps: vec![app("com.obsproject.obs-studio", "OBS")],
            noise: Some(NoiseLevel::Medium),
            ..scene(
                "streaming",
                "Streaming",
                auto(Position::Far, Tone::Natural),
                18,
            )
        },
        Scene {
            noise: Some(NoiseLevel::Medium),
            ..scene("video", "Video", auto(Position::Far, Tone::Bright), 13)
        },
        Scene {
            apps: vec![app("us.zoom.xos", "Zoom")],
            noise: Some(NoiseLevel::Strong),
            ..scene(
                "meetings",
                "Meetings",
                auto(Position::Near, Tone::Bright),
                10,
            )
        },
        Scene {
            eq: Some(Eq::Flat),
            compressor: Some(Compressor::Heavy),
            limiter: Some(true),
            noise: Some(NoiseLevel::Off),
            ..scene("voice-over", "Voice-over", Mode::Manual, 8)
        },
    ]
}

#[derive(Serialize, Deserialize)]
struct SceneFile {
    format: String,
    version: u32,
    scenes: Vec<Scene>,
}

fn parse(text: &str) -> Result<Vec<Scene>, PresetError> {
    let file: SceneFile =
        serde_json::from_str(text).map_err(|e| PresetError::Format(e.to_string()))?;
    if file.format != FORMAT {
        return Err(PresetError::Format(format!(
            "unexpected format \"{}\"",
            file.format
        )));
    }
    if file.version > VERSION {
        return Err(PresetError::Format(format!(
            "made by a newer Motiv8 (version {})",
            file.version
        )));
    }
    file.scenes.iter().try_for_each(Scene::validate)?;
    Ok(file.scenes)
}

fn write_atomic(path: &Path, scenes: &[Scene]) -> Result<(), PresetError> {
    let file = SceneFile {
        format: FORMAT.into(),
        version: VERSION,
        scenes: scenes.to_vec(),
    };
    let json =
        serde_json::to_string_pretty(&file).map_err(|e| PresetError::Format(e.to_string()))?;
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, json)?;
    fs::rename(&tmp, path)?;
    Ok(())
}

/// The user's scene list, persisted to `<dir>/scenes.json`.
#[derive(Debug)]
pub struct SceneStore {
    path: PathBuf,
    scenes: Vec<Scene>,
}

impl SceneStore {
    /// Loads the store, seeding the built-ins on first run.
    pub fn open(dir: impl AsRef<Path>) -> Result<Self, PresetError> {
        let path = dir.as_ref().join("scenes.json");
        let scenes = match fs::read_to_string(&path) {
            Ok(text) => {
                let mut scenes = parse(&text)?;
                // Scenes saved before noise cancellation existed: built-ins pick
                // up their default level once, user scenes stay Off.
                let defaults = built_in();
                let mut migrated = false;
                for scene in scenes.iter_mut().filter(|s| s.noise.is_none()) {
                    let level = defaults
                        .iter()
                        .find(|d| d.id == scene.id)
                        .and_then(|d| d.noise)
                        .unwrap_or_default();
                    scene.noise = Some(level);
                    migrated = true;
                }
                if migrated {
                    write_atomic(&path, &scenes)?;
                }
                scenes
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                let seeded = built_in();
                write_atomic(&path, &seeded)?;
                seeded
            }
            Err(e) => return Err(e.into()),
        };
        Ok(Self { path, scenes })
    }

    pub fn list(&self) -> &[Scene] {
        &self.scenes
    }

    pub fn get(&self, id: &str) -> Option<&Scene> {
        self.scenes.iter().find(|s| s.id == id)
    }

    /// Inserts or replaces by id (a blank id gets a fresh one). Returns the stored scene.
    pub fn save(&mut self, mut scene: Scene) -> Result<Scene, PresetError> {
        scene.name = scene.name.trim().to_string();
        scene.validate()?;
        if scene.id.is_empty() {
            scene.id = new_id();
        }
        match self.scenes.iter_mut().find(|s| s.id == scene.id) {
            Some(existing) => *existing = scene.clone(),
            None => self.scenes.push(scene.clone()),
        }
        write_atomic(&self.path, &self.scenes)?;
        Ok(scene)
    }

    pub fn delete(&mut self, id: &str) -> Result<(), PresetError> {
        let before = self.scenes.len();
        self.scenes.retain(|s| s.id != id);
        if self.scenes.len() == before {
            return Err(PresetError::NotFound(id.into()));
        }
        write_atomic(&self.path, &self.scenes)
    }

    /// Writes one scene as a shareable `.motiv8scene` file.
    pub fn export(&self, id: &str, to: impl AsRef<Path>) -> Result<(), PresetError> {
        let scene = self
            .get(id)
            .ok_or_else(|| PresetError::NotFound(id.into()))?;
        write_atomic(to.as_ref(), std::slice::from_ref(scene))
    }

    /// Adds every scene in a `.motiv8scene` (or `scenes.json`) file under fresh
    /// ids, renaming on clashes ("Podcast 2"). Nothing is added if any scene is invalid.
    pub fn import(&mut self, from: impl AsRef<Path>) -> Result<Vec<Scene>, PresetError> {
        let incoming = parse(&fs::read_to_string(from)?)?;
        let mut added = Vec::new();
        for mut scene in incoming {
            scene.id = new_id();
            scene.name = self.unique_name(&scene.name);
            self.scenes.push(scene.clone());
            added.push(scene);
        }
        write_atomic(&self.path, &self.scenes)?;
        Ok(added)
    }

    fn unique_name(&self, base: &str) -> String {
        let taken = |n: &str| self.scenes.iter().any(|s| s.name.eq_ignore_ascii_case(n));
        if !taken(base) {
            return base.to_string();
        }
        (2..)
            .map(|i| format!("{base} {i}"))
            .find(|n| !taken(n))
            .expect("unbounded")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::parse_line;
    use crate::sim::SimTransport;

    fn temp_dir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("motiv8-test-{tag}-{}", new_id()));
        fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn first_open_seeds_built_ins_and_persists() {
        let dir = temp_dir("seed");
        let store = SceneStore::open(&dir).unwrap();
        assert_eq!(store.list().len(), 5);
        assert!(dir.join("scenes.json").exists());
        let again = SceneStore::open(&dir).unwrap();
        assert_eq!(again.list(), store.list());
    }

    #[test]
    fn noise_defaults_and_migration_of_older_files() {
        let levels: Vec<_> = built_in().iter().map(Scene::noise_level).collect();
        use NoiseLevel::*;
        assert_eq!(levels, vec![Light, Medium, Medium, Strong, Off]);
        // A file from before noise cancellation: built-ins get defaults, user scenes Off.
        let dir = temp_dir("noise");
        let mut old: Vec<Scene> = built_in();
        let mut mine = old[0].clone();
        mine.id = "scene-mine".into();
        mine.name = "Mine".into();
        old.push(mine);
        old.iter_mut().for_each(|s| s.noise = None);
        write_atomic(&dir.join("scenes.json"), &old).unwrap();
        let store = SceneStore::open(&dir).unwrap();
        assert_eq!(store.get("meetings").unwrap().noise, Some(Strong));
        assert_eq!(store.get("scene-mine").unwrap().noise, Some(Off));
        let text = fs::read_to_string(dir.join("scenes.json")).unwrap();
        assert!(text.contains(r#""noise": "strong""#), "{text}");
        assert_eq!(NoiseLevel::Light.attenuation_db(), 12.0);
        assert_eq!(NoiseLevel::Strong.attenuation_db(), 36.0);
        assert_eq!(NoiseLevel::Custom(18).attenuation_db(), 18.0);
        let json = serde_json::to_string(&NoiseLevel::Custom(18)).unwrap();
        assert_eq!(json, r#"{"custom":18}"#);
        let mut over = built_in()[0].clone();
        over.noise = Some(NoiseLevel::Custom(41));
        assert!(over.validate().is_err());
    }

    #[test]
    fn app_rules_pick_enabled_scenes_only() {
        let mut scenes = built_in();
        assert_eq!(
            Scene::for_app(&scenes, "us.zoom.xos").unwrap().id,
            "meetings"
        );
        scenes[3].apps[0].enabled = false;
        assert!(Scene::for_app(&scenes, "us.zoom.xos").is_none());
        assert!(Scene::for_app(&scenes, "com.apple.Safari").is_none());
        let legacy = r#"{"bundle_id":"x","name":"X"}"#;
        assert!(serde_json::from_str::<AppRef>(legacy).unwrap().enabled);
    }

    #[test]
    fn json_is_readable_and_stable() {
        let json = serde_json::to_string(&built_in()[1]).unwrap();
        assert!(
            json.contains(r#""mode":{"type":"auto-level","position":"far","tone":"natural"}"#),
            "{json}"
        );
        assert!(!json.contains("gain_steps"));
    }

    #[test]
    fn save_update_delete_round_trip() {
        let dir = temp_dir("crud");
        let mut store = SceneStore::open(&dir).unwrap();
        let mut mine = Scene::capture("  My Show ", &Mv7State::default());
        mine.id.clear();
        let saved = store.save(mine).unwrap();
        assert_eq!(saved.name, "My Show");
        assert!(!saved.id.is_empty());
        let mut renamed = saved.clone();
        renamed.name = "My Show Live".into();
        store.save(renamed).unwrap();
        let reopened = SceneStore::open(&dir).unwrap();
        assert_eq!(reopened.get(&saved.id).unwrap().name, "My Show Live");
        let mut store = reopened;
        store.delete(&saved.id).unwrap();
        assert!(matches!(
            store.delete(&saved.id),
            Err(PresetError::NotFound(_))
        ));
    }

    #[test]
    fn rejects_invalid_scenes() {
        let dir = temp_dir("invalid");
        let mut store = SceneStore::open(&dir).unwrap();
        let mut s = built_in()[0].clone();
        s.id.clear();
        s.monitor_mix = 30;
        assert!(matches!(
            store.save(s.clone()),
            Err(PresetError::Invalid { .. })
        ));
        s.monitor_mix = 13;
        s.name = "   ".into();
        assert!(matches!(store.save(s), Err(PresetError::Invalid { .. })));
    }

    #[test]
    fn export_then_import_renames_clashes() {
        let a = temp_dir("export");
        let store = SceneStore::open(&a).unwrap();
        let file = a.join("podcast.motiv8scene");
        store.export("podcast", &file).unwrap();
        let b = temp_dir("import");
        let mut other = SceneStore::open(&b).unwrap();
        let added = other.import(&file).unwrap();
        assert_eq!(added.len(), 1);
        assert_eq!(added[0].name, "Podcast 2");
        assert_ne!(added[0].id, "podcast");
        assert_eq!(other.list().len(), 6);
    }

    #[test]
    fn import_refuses_foreign_or_newer_files() {
        let d = temp_dir("foreign");
        let mut store = SceneStore::open(&d).unwrap();
        let f = d.join("x.motiv8scene");
        fs::write(&f, r#"{"format":"something-else","version":1,"scenes":[]}"#).unwrap();
        assert!(matches!(store.import(&f), Err(PresetError::Format(_))));
        fs::write(&f, r#"{"format":"motiv8-scenes","version":99,"scenes":[]}"#).unwrap();
        assert!(matches!(store.import(&f), Err(PresetError::Format(_))));
        fs::write(&f, "not json").unwrap();
        assert!(matches!(store.import(&f), Err(PresetError::Format(_))));
        assert_eq!(store.list().len(), 5);
    }

    #[test]
    fn settings_put_mode_first_and_skip_manual_fields_in_auto() {
        let manual = &built_in()[0];
        let s = manual.settings();
        assert_eq!(s[0], Setting::Mode(Mode::Manual));
        assert!(s.contains(&Setting::Compressor(Compressor::Medium)));
        let mut auto = built_in()[1].clone();
        auto.eq = Some(Eq::Flat);
        assert!(!auto.settings().iter().any(|x| matches!(x, Setting::Eq(_))));
    }

    #[test]
    fn capture_matches_itself_and_applies_to_a_mic() {
        let session = Session::open(Box::new(SimTransport::default()), Box::new(|_| {}));
        let state = session.refresh().unwrap();
        let here = Scene::capture("Here", &state);
        assert!(here.matches(&state));
        let podcast = &built_in()[0];
        assert!(!podcast.matches(&state));
        podcast.apply(&session).unwrap();
        assert!(podcast.matches(&session.state()));
        let mut changed = session.state();
        changed.apply(&parse_line("block 22 002026F3002026F3"));
        assert!(!podcast.matches(&changed));
    }
}
