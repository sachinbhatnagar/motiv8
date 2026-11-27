//! Hardware-in-the-loop tests against a real, connected MV7.
//!
//! Run with: `cargo test -p motiv8-core --features hil --test hil -- --test-threads=1`
//!
//! Every test snapshots the mic and restores it when done, even on failure.
//! Changes are brief (well under a second each) and only touch settings.
#![cfg(feature = "hil")]

use motiv8_core::device::{
    Compressor, Eq, Gain, Mode, MonitorMix, Mv7State, Position, Setting, Tone,
};
use motiv8_core::manager::{Backend, HidBackend};
use motiv8_core::protocol::DeviceError;
use motiv8_core::session::{Session, SessionError};

fn connect() -> Session {
    let mut backend = HidBackend::new().expect("hidapi");
    let path = backend
        .scan()
        .into_iter()
        .next()
        .expect("an MV7 must be connected for HIL tests");
    let session = Session::open(backend.open(&path).expect("open MV7"), Box::new(|_| {}));
    session.refresh().expect("initial refresh");
    session
}

/// Restores the original settings when dropped.
struct Restore<'a> {
    session: &'a Session,
    original: Mv7State,
}

impl<'a> Restore<'a> {
    fn new(session: &'a Session) -> Self {
        Self {
            session,
            original: session.refresh().expect("snapshot"),
        }
    }
}

impl Drop for Restore<'_> {
    fn drop(&mut self) {
        let o = &self.original;
        let s = self.session;
        let now = s.refresh().unwrap_or_default();
        // Gain and dynamics can only be written in Manual mode.
        let manual_only_dirty = now.input_gain != o.input_gain
            || now.eq != o.eq
            || now.compressor != o.compressor
            || now.limiter != o.limiter;
        if manual_only_dirty {
            let _ = s.set(Setting::Mode(Mode::Manual));
            if let Some(v) = o.input_gain {
                let _ = s.set(Setting::InputGain(v));
            }
            if let Some(v) = o.eq {
                let _ = s.set(Setting::Eq(v));
            }
            if let Some(v) = o.compressor {
                let _ = s.set(Setting::Compressor(v));
            }
            if let Some(v) = o.limiter {
                let _ = s.set(Setting::Limiter(v));
            }
        }
        if let Some(v) = o.mode {
            let _ = s.set(Setting::Mode(v));
        }
        if let Some(v) = o.headphone_volume_db {
            let _ = s.set(Setting::HeadphoneVolumeDb(v));
        }
        if let Some(v) = o.monitor_mix {
            let _ = s.set(Setting::MonitorMix(v));
        }
        if let Some(v) = o.led_dim {
            let _ = s.set(Setting::LedDim(v));
        }
        if let Some(v) = o.led_meter {
            let _ = s.set(Setting::LedMeter(v));
        }
        if let Some(v) = o.panel_lock {
            let _ = s.set(Setting::PanelLock(v));
        }
        if let Some(v) = o.mic_mute {
            let _ = s.set(Setting::MicMute(v));
        }
        let after = s.refresh().expect("re-read after restore");
        let mut after_cmp = after.clone();
        let mut orig_cmp = o.clone();
        // Auto Level moves the gain on its own; don't compare it in Auto modes.
        if o.mode != Some(Mode::Manual) {
            after_cmp.input_gain = None;
            orig_cmp.input_gain = None;
        }
        if !std::thread::panicking() {
            assert_eq!(
                after_cmp, orig_cmp,
                "mic was not restored to its original state"
            );
        }
    }
}

#[test]
fn reads_identity() {
    let s = connect();
    let st = s.state();
    assert!(st.serial.is_some());
    assert!(st.pkg_version.is_some());
    assert!(st.mode.is_some());
    assert_eq!(st.blocks.len(), 10);
}

#[test]
fn toggles_led_dim_and_meter() {
    let s = connect();
    let _r = Restore::new(&s);
    for b in [true, false] {
        s.set(Setting::LedDim(b)).unwrap();
        assert_eq!(s.refresh().unwrap().led_dim, Some(b));
        s.set(Setting::LedMeter(b)).unwrap();
        assert_eq!(s.refresh().unwrap().led_meter, Some(b));
    }
}

#[test]
fn nudges_headphone_volume_and_monitor_mix() {
    let s = connect();
    let r = Restore::new(&s);
    let vol = r.original.headphone_volume_db.unwrap();
    let target = if vol > -20 { vol - 1 } else { vol + 1 };
    s.set(Setting::HeadphoneVolumeDb(target)).unwrap();
    assert_eq!(s.refresh().unwrap().headphone_volume_db, Some(target));

    let mix = r.original.monitor_mix.unwrap().position();
    let other = MonitorMix::new(if mix < 26 { mix + 1 } else { mix - 1 }).unwrap();
    s.set(Setting::MonitorMix(other)).unwrap();
    assert_eq!(s.refresh().unwrap().monitor_mix, Some(other));
}

#[test]
fn every_auto_level_mode_is_accepted_and_gain_is_locked_there() {
    let s = connect();
    let _r = Restore::new(&s);
    let modes = [
        (Position::Near, Tone::Natural),
        (Position::Near, Tone::Dark),
        (Position::Far, Tone::Bright),
    ];
    for (position, tone) in modes {
        let mode = Mode::AutoLevel { position, tone };
        s.set(Setting::Mode(mode)).unwrap();
        assert_eq!(s.refresh().unwrap().mode, Some(mode));
    }
    assert_eq!(
        s.set(Setting::InputGain(Gain::nearest(21.0))),
        Err(SessionError::Device(DeviceError::Locked))
    );
}

#[test]
fn manual_mode_gain_eq_compressor_limiter() {
    let s = connect();
    let r = Restore::new(&s);
    s.set(Setting::Mode(Mode::Manual)).unwrap();

    // Walk the gain grid around the current value, including both ends.
    let gain = s.refresh().unwrap().input_gain.unwrap();
    let neighbour = Gain::from_steps(if gain < Gain::MAX {
        gain.steps() + 1
    } else {
        gain.steps() - 1
    })
    .unwrap();
    for target in [neighbour, Gain::MIN, Gain::MAX, gain] {
        s.set(Setting::InputGain(target)).unwrap();
        assert_eq!(s.refresh().unwrap().input_gain, Some(target));
    }

    for eq in [
        Eq::HighPass,
        Eq::PresenceBoost,
        Eq::HighPassAndPresenceBoost,
        Eq::Flat,
    ] {
        s.set(Setting::Eq(eq)).unwrap();
        assert_eq!(s.refresh().unwrap().eq, Some(eq));
    }
    for c in [
        Compressor::Light,
        Compressor::Medium,
        Compressor::Heavy,
        Compressor::Off,
    ] {
        s.set(Setting::Compressor(c)).unwrap();
        assert_eq!(s.refresh().unwrap().compressor, Some(c));
    }
    let lim = r.original.limiter.unwrap();
    s.set(Setting::Limiter(!lim)).unwrap();
    assert_eq!(s.refresh().unwrap().limiter, Some(!lim));
}

#[test]
fn rejects_bad_values() {
    let s = connect();
    assert!(matches!(
        s.request_ok("dimMode maybe"),
        Err(SessionError::Device(DeviceError::Rejected(_)))
    ));
    assert_eq!(s.set(Setting::MicMute(s.state().mic_mute.unwrap())), Ok(()));
}
