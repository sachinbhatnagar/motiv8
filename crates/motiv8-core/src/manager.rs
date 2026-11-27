//! Hot-plug discovery and the registry of connected MV7s, keyed by serial number.
//!
//! hidapi has no plug/unplug callbacks, so a background thread re-enumerates
//! on a short interval (cheap: it only walks the IOKit registry). New devices
//! are opened, fully read, and announced; vanished ones are dropped.

use crate::device::Mv7State;
use crate::session::{Event, Session};
use crate::transport::Transport;
use crate::transport::hid::{HidTransport, enumerate};
use hidapi::HidApi;
use std::collections::BTreeMap;
use std::io;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread::{self, JoinHandle};
use std::time::Duration;

/// Source of device paths and transports. Real hardware or the simulator.
pub trait Backend: Send + 'static {
    /// Paths of every MV7 control interface currently connected.
    fn scan(&mut self) -> Vec<String>;
    fn open(&mut self, path: &str) -> io::Result<Box<dyn Transport>>;
}

pub struct HidBackend {
    api: HidApi,
}

impl HidBackend {
    pub fn new() -> io::Result<Self> {
        let api = HidApi::new().map_err(|e| io::Error::other(e.to_string()))?;
        Ok(Self { api })
    }
}

impl Backend for HidBackend {
    fn scan(&mut self) -> Vec<String> {
        let _ = self.api.refresh_devices();
        enumerate(&self.api).into_iter().map(|i| i.path).collect()
    }

    fn open(&mut self, path: &str) -> io::Result<Box<dyn Transport>> {
        Ok(Box::new(HidTransport::open(&self.api, path)?))
    }
}

#[derive(Clone)]
pub enum ManagerEvent {
    /// A mic was connected and fully read.
    Attached {
        serial: String,
        session: Arc<Session>,
    },
    /// A connected mic's state changed (from the app or its touch panel).
    Changed { serial: String, state: Mv7State },
    /// A mic was unplugged.
    Detached { serial: String },
}

impl std::fmt::Debug for ManagerEvent {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Attached { serial, .. } => write!(f, "Attached({serial})"),
            Self::Changed { serial, .. } => write!(f, "Changed({serial})"),
            Self::Detached { serial } => write!(f, "Detached({serial})"),
        }
    }
}

pub type ManagerSink = Arc<dyn Fn(ManagerEvent) + Send + Sync + 'static>;

pub struct Manager {
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

struct Connected {
    serial: String,
    session: Arc<Session>,
}

impl Manager {
    pub const DEFAULT_POLL: Duration = Duration::from_millis(750);

    pub fn start(mut backend: impl Backend, poll: Duration, sink: ManagerSink) -> Self {
        let stop = Arc::new(AtomicBool::new(false));
        let stop_flag = Arc::clone(&stop);
        let thread = thread::Builder::new()
            .name("motiv8-manager".into())
            .spawn(move || {
                let mut devices: BTreeMap<String, Connected> = BTreeMap::new();
                while !stop_flag.load(Ordering::Relaxed) {
                    let present = backend.scan();
                    devices.retain(|path, dev| {
                        let keep = present.contains(path);
                        if !keep {
                            sink(ManagerEvent::Detached {
                                serial: dev.serial.clone(),
                            });
                        }
                        keep
                    });
                    for path in present {
                        if devices.contains_key(&path) {
                            continue;
                        }
                        if let Some(dev) = attach(&mut backend, &path, &sink) {
                            sink(ManagerEvent::Attached {
                                serial: dev.serial.clone(),
                                session: Arc::clone(&dev.session),
                            });
                            devices.insert(path, dev);
                        }
                    }
                    thread::sleep(poll);
                }
                for dev in devices.into_values() {
                    sink(ManagerEvent::Detached { serial: dev.serial });
                }
            })
            .expect("spawn manager");
        Self {
            stop,
            thread: Some(thread),
        }
    }
}

/// Opens a device and reads it fully. Returns `None` to retry on the next scan
/// (e.g. the mic is still booting right after being plugged in).
fn attach(backend: &mut impl Backend, path: &str, sink: &ManagerSink) -> Option<Connected> {
    let transport = backend.open(path).ok()?;
    let sink = Arc::clone(sink);
    // Startup reads are reported once via `Attached`, not as a burst of changes.
    let attached = Arc::new(AtomicBool::new(false));
    let attached_flag = Arc::clone(&attached);
    let session = Session::open(
        transport,
        Box::new(move |event| {
            if let Event::StateChanged(state) = event {
                if !attached_flag.load(Ordering::Relaxed) {
                    return;
                }
                if let Some(serial) = state.serial.clone() {
                    sink(ManagerEvent::Changed { serial, state });
                }
            }
        }),
    );
    session.boot().ok()?;
    let state = session.refresh().ok()?;
    let serial = state.serial?;
    attached.store(true, Ordering::Relaxed);
    Some(Connected {
        serial,
        session: Arc::new(session),
    })
}

impl Drop for Manager {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sim::{SimTransport, SimulatedMv7};
    use std::sync::Mutex;
    use std::sync::mpsc;
    use std::time::Instant;

    #[derive(Clone, Default)]
    struct SimBackend {
        plugged: Arc<Mutex<Vec<String>>>,
    }

    impl Backend for SimBackend {
        fn scan(&mut self) -> Vec<String> {
            self.plugged.lock().unwrap().clone()
        }
        fn open(&mut self, _path: &str) -> io::Result<Box<dyn Transport>> {
            Ok(Box::new(SimTransport::new(SimulatedMv7::default())))
        }
    }

    fn wait_for(
        rx: &mpsc::Receiver<ManagerEvent>,
        pred: impl Fn(&ManagerEvent) -> bool,
    ) -> ManagerEvent {
        let deadline = Instant::now() + Duration::from_secs(10);
        loop {
            let left = deadline.saturating_duration_since(Instant::now());
            let e = rx.recv_timeout(left).expect("event before deadline");
            if pred(&e) {
                return e;
            }
        }
    }

    #[test]
    fn attaches_and_detaches_on_plug_events() {
        let backend = SimBackend::default();
        let plugged = Arc::clone(&backend.plugged);
        let (tx, rx) = mpsc::channel();
        let tx = Mutex::new(tx);
        let _m = Manager::start(
            backend,
            Duration::from_millis(10),
            Arc::new(move |e| {
                let _ = tx.lock().unwrap().send(e);
            }),
        );

        plugged.lock().unwrap().push("sim-1".into());
        let attached = wait_for(&rx, |e| matches!(e, ManagerEvent::Attached { .. }));
        let ManagerEvent::Attached { serial, session } = attached else {
            unreachable!()
        };
        assert_eq!(serial, "0000000000000000");
        assert_eq!(session.state().pkg_version.as_deref(), Some("1.2.19"));

        plugged.lock().unwrap().clear();
        let detached = wait_for(&rx, |e| matches!(e, ManagerEvent::Detached { .. }));
        assert!(
            matches!(detached, ManagerEvent::Detached { serial } if serial == "0000000000000000")
        );
    }
}
