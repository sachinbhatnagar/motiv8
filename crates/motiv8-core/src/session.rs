//! A live connection to one MV7.
//!
//! A worker thread owns the [`Transport`]. It sends one command at a time with
//! MOTIV's pacing (50 ms between commands, 2 s after a mode change), reads
//! every report, keeps [`Mv7State`] current and reports changes, including
//! ones made on the mic's touch panel, through an event callback.

use crate::correlate::{Command, Correlator, RequestId, Routed, first_error};
use crate::device::{Mv7State, Setting, block};
use crate::protocol::{
    BlockData, DeviceError, LineFramer, ProtocolError, Reply, encode_command, parse_line,
};
use crate::transport::Transport;
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender, TryRecvError};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};
use thiserror::Error;

const COMMAND_GAP: Duration = Duration::from_millis(50);
const MODE_CHANGE_GAP: Duration = Duration::from_millis(2000);
const POLL: Duration = Duration::from_millis(5);
pub const DEFAULT_TIMEOUT: Duration = Duration::from_millis(1500);

#[derive(Debug, Clone, Error, PartialEq, Eq)]
pub enum SessionError {
    #[error("device did not answer in time")]
    Timeout,
    #[error("device rejected the command: {0:?}")]
    Device(DeviceError),
    #[error("device disconnected")]
    Disconnected,
    #[error("I/O error: {0}")]
    Io(String),
    #[error(transparent)]
    Protocol(#[from] ProtocolError),
}

/// Something the app should react to.
#[derive(Debug, Clone, PartialEq)]
pub enum Event {
    /// The cached state changed (response, write echo or touch-panel push).
    StateChanged(Mv7State),
    /// The device stopped responding at the transport level.
    Disconnected,
}

pub type EventSink = Box<dyn Fn(Event) + Send + 'static>;

type ReplyTx = Sender<Result<Vec<Reply>, SessionError>>;

struct Job {
    command: Command,
    timeout: Duration,
    reply: ReplyTx,
}

pub struct Session {
    jobs: Option<Sender<Job>>,
    state: Arc<Mutex<Mv7State>>,
    worker: Option<JoinHandle<()>>,
}

impl Session {
    /// Starts the worker thread. Nothing is sent until the first request.
    pub fn open(transport: Box<dyn Transport>, events: EventSink) -> Self {
        let (tx, rx) = mpsc::channel();
        let state = Arc::new(Mutex::new(Mv7State::default()));
        let worker_state = Arc::clone(&state);
        let worker = thread::Builder::new()
            .name("motiv8-mv7".into())
            .spawn(move || Worker::new(transport, rx, worker_state, events).run())
            .expect("spawn session worker");
        Self {
            jobs: Some(tx),
            state,
            worker: Some(worker),
        }
    }

    /// Sends raw command text and waits for its reply lines.
    pub fn request(&self, text: &str) -> Result<Vec<Reply>, SessionError> {
        self.request_with_timeout(text, DEFAULT_TIMEOUT)
    }

    pub fn request_with_timeout(
        &self,
        text: &str,
        timeout: Duration,
    ) -> Result<Vec<Reply>, SessionError> {
        encode_command(text)?;
        let (reply_tx, reply_rx) = mpsc::channel();
        let job = Job {
            command: Command::new(text),
            timeout,
            reply: reply_tx,
        };
        self.jobs
            .as_ref()
            .ok_or(SessionError::Disconnected)?
            .send(job)
            .map_err(|_| SessionError::Disconnected)?;
        reply_rx.recv().map_err(|_| SessionError::Disconnected)?
    }

    /// Like [`request`](Self::request) but turns a device error reply into `Err`.
    pub fn request_ok(&self, text: &str) -> Result<Vec<Reply>, SessionError> {
        let replies = self.request(text)?;
        match first_error(&replies) {
            Some(e) => Err(SessionError::Device(e.clone())),
            None => Ok(replies),
        }
    }

    /// Applies one setting; the device's echo updates the cached state.
    pub fn set(&self, setting: Setting) -> Result<(), SessionError> {
        let replies = self.request_ok(&setting.command())?;
        if replies.iter().any(|r| {
            matches!(
                r,
                Reply::Block {
                    data: BlockData::NotValid,
                    ..
                }
            )
        }) {
            return Err(SessionError::Device(DeviceError::Rejected(
                "block not valid".into(),
            )));
        }
        Ok(())
    }

    /// Reads identity, every setting and every DSP block into the cache.
    /// Commands this firmware doesn't know are skipped, not treated as failures.
    pub fn refresh(&self) -> Result<Mv7State, SessionError> {
        const IDENTITY: [&str; 5] = [
            "serialNum",
            "pkgVersion",
            "dspVersion",
            "fwVersion",
            "interfaceId",
        ];
        const VALUES: [&str; 10] = [
            "micMute",
            "inputGain",
            "volume",
            "dspMode",
            "lock",
            "meterMode",
            "dimMode",
            "rateMismatch",
            "getSampleRate",
            "audioMute",
        ];
        for cmd in IDENTITY.iter().chain(VALUES.iter()) {
            match self.request(cmd) {
                Ok(_) | Err(SessionError::Device(_)) => {}
                Err(e) => return Err(e),
            }
        }
        for id in block::REFRESH {
            self.request(&format!("getBlock {id:02X}"))?;
        }
        Ok(self.state())
    }

    /// Sends `bootDSP C`, which (verified on hardware) is what makes the mic
    /// push touch-panel changes such as `micMute=on`. Mirrors MOTIV: retries
    /// while the DSP reports `isBooting`, and briefly lifts a panel lock if the
    /// mic answers `Locked`, restoring it afterwards.
    pub fn boot(&self) -> Result<(), SessionError> {
        let mut lifted_lock = false;
        let result = (|| {
            for _ in 0..20 {
                match self.request("bootDSP C") {
                    Ok(replies)
                        if replies
                            .iter()
                            .any(|r| matches!(r, Reply::Text(t) if t.contains("dspBooted"))) =>
                    {
                        return Ok(());
                    }
                    Err(SessionError::Device(DeviceError::Locked)) if !lifted_lock => {
                        self.request_ok("lock off")?;
                        lifted_lock = true;
                    }
                    Ok(_) => thread::sleep(Duration::from_millis(500)), // isBooting
                    Err(e) => return Err(e),
                }
            }
            Err(SessionError::Timeout)
        })();
        if lifted_lock {
            self.request_ok("lock on")?;
        }
        result
    }

    /// Flashes the mic's LEDs.
    pub fn identify(&self) -> Result<(), SessionError> {
        self.request_ok("identify").map(|_| ())
    }

    /// Snapshot of the last known state.
    pub fn state(&self) -> Mv7State {
        self.state.lock().expect("state lock").clone()
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        self.jobs.take(); // closes the channel; the worker exits when idle
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

struct InFlight {
    id: RequestId,
    deadline: Instant,
    reply: ReplyTx,
}

struct Worker {
    transport: Box<dyn Transport>,
    jobs: Receiver<Job>,
    state: Arc<Mutex<Mv7State>>,
    events: EventSink,
    framer: LineFramer,
    correlator: Correlator,
    in_flight: Option<InFlight>,
    next_write: Instant,
    jobs_closed: bool,
}

impl Worker {
    fn new(
        transport: Box<dyn Transport>,
        jobs: Receiver<Job>,
        state: Arc<Mutex<Mv7State>>,
        events: EventSink,
    ) -> Self {
        Self {
            transport,
            jobs,
            state,
            events,
            framer: LineFramer::new(),
            correlator: Correlator::new(),
            in_flight: None,
            next_write: Instant::now(),
            jobs_closed: false,
        }
    }

    fn run(mut self) {
        loop {
            if self.in_flight.is_none() && Instant::now() >= self.next_write {
                if self.jobs_closed {
                    return;
                }
                match self.jobs.try_recv() {
                    Ok(job) => {
                        if let Err(e) = self.send(job) {
                            self.disconnect(e);
                            return;
                        }
                    }
                    Err(TryRecvError::Empty) => {}
                    Err(TryRecvError::Disconnected) => self.jobs_closed = true,
                }
            }
            match self.transport.read_report(POLL) {
                Ok(Some(report)) => {
                    for line in self.framer.push_report(&report) {
                        self.on_line(&line);
                    }
                }
                Ok(None) => {}
                Err(e) => {
                    self.disconnect(SessionError::Io(e.to_string()));
                    return;
                }
            }
            self.expire();
            if self.in_flight.is_none() && self.jobs_closed {
                return;
            }
            if self.in_flight.is_none() && !self.jobs_closed && Instant::now() >= self.next_write {
                // Idle: block briefly on the job queue so we don't spin.
                match self.jobs.recv_timeout(POLL) {
                    Ok(job) => {
                        if let Err(e) = self.send(job) {
                            self.disconnect(e);
                            return;
                        }
                    }
                    Err(RecvTimeoutError::Timeout) => {}
                    Err(RecvTimeoutError::Disconnected) => self.jobs_closed = true,
                }
            }
        }
    }

    fn send(&mut self, job: Job) -> Result<(), SessionError> {
        let report = match encode_command(&job.command.text) {
            Ok(r) => r,
            Err(e) => {
                let _ = job.reply.send(Err(e.into()));
                return Ok(());
            }
        };
        if let Err(e) = self.transport.write_report(&report) {
            let err = SessionError::Io(e.to_string());
            let _ = job.reply.send(Err(err.clone()));
            return Err(err);
        }
        let is_mode_change = job.command.text.starts_with("dspMode ");
        let now = Instant::now();
        self.next_write = now
            + if is_mode_change {
                MODE_CHANGE_GAP
            } else {
                COMMAND_GAP
            };
        let id = self.correlator.submit(job.command);
        self.in_flight = Some(InFlight {
            id,
            deadline: now + job.timeout,
            reply: job.reply,
        });
        Ok(())
    }

    fn on_line(&mut self, line: &str) {
        let reply = parse_line(line);
        let changed = {
            let mut state = self.state.lock().expect("state lock");
            state.apply(&reply).then(|| state.clone())
        };
        if let Some(snapshot) = changed {
            (self.events)(Event::StateChanged(snapshot));
        }
        if let Routed::Complete { id, replies } = self.correlator.on_reply(reply) {
            if let Some(f) = self.in_flight.take_if(|f| f.id == id) {
                let _ = f.reply.send(Ok(replies));
            }
        }
    }

    fn expire(&mut self) {
        if let Some(f) = self.in_flight.take_if(|f| Instant::now() >= f.deadline) {
            self.correlator.cancel(f.id);
            let _ = f.reply.send(Err(SessionError::Timeout));
        }
    }

    fn disconnect(&mut self, error: SessionError) {
        if let Some(f) = self.in_flight.take() {
            let _ = f.reply.send(Err(error));
        }
        while let Ok(job) = self.jobs.try_recv() {
            let _ = job.reply.send(Err(SessionError::Disconnected));
        }
        (self.events)(Event::Disconnected);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::device::{Eq, Gain, Mode, MonitorMix};
    use crate::sim::SimTransport;

    fn sim_session() -> (Session, Receiver<Event>) {
        let (tx, rx) = mpsc::channel();
        let tx = Mutex::new(tx);
        let session = Session::open(
            Box::new(SimTransport::default()),
            Box::new(move |e| {
                let _ = tx.lock().unwrap().send(e);
            }),
        );
        (session, rx)
    }

    #[test]
    fn refresh_populates_state() {
        let (s, events) = sim_session();
        let state = s.refresh().unwrap();
        assert_eq!(state.pkg_version.as_deref(), Some("1.2.19"));
        assert_eq!(state.monitor_mix, Some(MonitorMix::MIDPOINT));
        assert_eq!(state.blocks.len(), block::REFRESH.len());
        assert!(
            events
                .try_iter()
                .any(|e| matches!(e, Event::StateChanged(_)))
        );
    }

    #[test]
    fn gain_is_locked_in_auto_level_then_settable_in_manual() {
        let (s, _events) = sim_session();
        s.refresh().unwrap();
        assert_eq!(
            s.set(Setting::InputGain(Gain::nearest(30.0))),
            Err(SessionError::Device(DeviceError::Locked))
        );
        s.set(Setting::Mode(Mode::Manual)).unwrap();
        s.set(Setting::InputGain(Gain::nearest(30.0))).unwrap();
        s.set(Setting::Eq(Eq::PresenceBoost)).unwrap();
        let st = s.state();
        assert_eq!(st.input_gain, Some(Gain::nearest(30.0)));
        assert_eq!(st.eq, Some(Eq::PresenceBoost));
    }

    #[test]
    fn unknown_command_is_a_device_error() {
        let (s, _events) = sim_session();
        assert_eq!(
            s.request_ok("bogusCmd"),
            Err(SessionError::Device(DeviceError::NoSuchCommand(
                "bogusCmd".into()
            )))
        );
    }

    #[test]
    fn invalid_command_text_is_rejected_before_sending() {
        let (s, _events) = sim_session();
        assert!(matches!(s.request("a\nb"), Err(SessionError::Protocol(_))));
    }
}
