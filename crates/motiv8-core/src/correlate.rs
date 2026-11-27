//! Matches reply lines to the commands that caused them.
//!
//! The MV7 answers most commands with one line, but some answer with several
//! (`getSampleRate`), some answer without a `key=` prefix (`getSN`, `identify`),
//! and the touch panel pushes unsolicited lines at any time. The correlator
//! keeps pending requests in send order and routes every incoming reply either
//! to a request or out as a push event.

use crate::protocol::{DeviceError, Reply};
use std::collections::VecDeque;

/// What a command's reply looks like.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Expectation {
    /// One `key=value` line with this key.
    Key(String),
    /// Several `key=value` lines; complete once every key has arrived.
    AllKeys(Vec<String>),
    /// One `block <id> ...` line.
    Block(u8),
    /// The next line that is not `key=value` or a block (e.g. `getSN`, `identify`).
    NextLine,
}

/// A command text plus the reply shape it expects.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Command {
    pub text: String,
    pub expect: Expectation,
}

impl Command {
    /// Derives the expectation from the command text using the observed protocol.
    pub fn new(text: impl Into<String>) -> Self {
        let text = text.into();
        let mut words = text.split_whitespace();
        let name = words.next().unwrap_or_default();
        let arg = words.next();
        let expect = match (name, arg) {
            ("getBlock" | "setBlock", Some(id)) => match u8::from_str_radix(id, 16) {
                Ok(id) => Expectation::Block(id),
                Err(_) => Expectation::NextLine,
            },
            ("getSampleRate", None) => Expectation::AllKeys(vec![
                "CurrentRate".into(),
                "outDepth".into(),
                "inDepth".into(),
            ]),
            ("getSampleRate", Some("in")) => Expectation::Key("inRate".into()),
            ("getSampleRate", Some("out")) => Expectation::Key("outRate".into()),
            // `bootDSP C` answers a bare `dspBooted` (or `isBooting`).
            ("getSN" | "identify" | "help" | "bootDSP", _) => Expectation::NextLine,
            // Reads (`micMute`) and writes (`micMute on`) both answer `micMute=...`.
            (name, _) => Expectation::Key(name.to_string()),
        };
        Self { text, expect }
    }

    /// First word of the command, as echoed in `No such command: <name>`.
    pub fn name(&self) -> &str {
        self.text.split_whitespace().next().unwrap_or_default()
    }

    /// Whether `reply` belongs to this command.
    ///
    /// Called for each pending command in send order; the first that accepts
    /// a reply gets it. Replies nobody accepts become push events, so being too
    /// greedy here would swallow touch-panel changes, and being too strict
    /// would leave requests waiting until they time out.
    pub fn accepts(&self, reply: &Reply) -> bool {
        match (&self.expect, reply) {
            // An unknown-command error names the command it rejects.
            (_, Reply::Error(DeviceError::NoSuchCommand(name))) => name == self.name(),
            // A nameless rejection goes to the oldest pending command (asked first).
            (_, Reply::Error(DeviceError::Rejected(_) | DeviceError::Locked)) => true,
            (Expectation::Key(k), Reply::Value { key, .. }) => key == k,
            (Expectation::AllKeys(keys), Reply::Value { key, .. }) => keys.contains(key),
            // `block <id> Not valid` is still this block's answer.
            (Expectation::Block(id), Reply::Block { id: got, .. }) => got == id,
            // Never take values or blocks here: those may be touch-panel pushes.
            (Expectation::NextLine, Reply::Text(_) | Reply::Ok) => true,
            _ => false,
        }
    }

    fn is_complete(&self, collected: &[Reply]) -> bool {
        if collected.iter().any(|r| matches!(r, Reply::Error(_))) {
            return true;
        }
        match &self.expect {
            Expectation::AllKeys(keys) => keys.iter().all(|k| {
                collected
                    .iter()
                    .any(|r| matches!(r, Reply::Value { key, .. } if key == k))
            }),
            _ => !collected.is_empty(),
        }
    }
}

/// Handle for a submitted command.
pub type RequestId = u64;

/// Where a reply went.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Routed {
    /// Accepted by a request that still needs more lines.
    Partial(RequestId),
    /// Completed a request; carries every line it collected.
    Complete { id: RequestId, replies: Vec<Reply> },
    /// Nobody was waiting for it: an unsolicited change from the device.
    Push(Reply),
}

#[derive(Debug)]
struct Pending {
    id: RequestId,
    command: Command,
    collected: Vec<Reply>,
}

/// Tracks in-flight commands for one device.
#[derive(Debug, Default)]
pub struct Correlator {
    next_id: RequestId,
    pending: VecDeque<Pending>,
}

impl Correlator {
    pub fn new() -> Self {
        Self::default()
    }

    /// Registers a command that has just been written to the device.
    pub fn submit(&mut self, command: Command) -> RequestId {
        let id = self.next_id;
        self.next_id += 1;
        self.pending.push_back(Pending {
            id,
            command,
            collected: Vec::new(),
        });
        id
    }

    pub fn on_reply(&mut self, reply: Reply) -> Routed {
        let Some(index) = self.pending.iter().position(|p| p.command.accepts(&reply)) else {
            return Routed::Push(reply);
        };
        let pending = &mut self.pending[index];
        pending.collected.push(reply);
        if pending.command.is_complete(&pending.collected) {
            let done = self.pending.remove(index).expect("index is valid");
            Routed::Complete {
                id: done.id,
                replies: done.collected,
            }
        } else {
            Routed::Partial(pending.id)
        }
    }

    /// Drops a request that timed out, returning whatever it collected.
    pub fn cancel(&mut self, id: RequestId) -> Option<Vec<Reply>> {
        let index = self.pending.iter().position(|p| p.id == id)?;
        self.pending.remove(index).map(|p| p.collected)
    }

    pub fn in_flight(&self) -> usize {
        self.pending.len()
    }
}

/// Convenience for callers that only care whether a completed request failed.
pub fn first_error(replies: &[Reply]) -> Option<&DeviceError> {
    replies.iter().find_map(|r| match r {
        Reply::Error(e) => Some(e),
        _ => None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::parse_line;

    fn route(c: &mut Correlator, line: &str) -> Routed {
        c.on_reply(parse_line(line))
    }

    #[test]
    fn derives_expectations() {
        assert_eq!(
            Command::new("micMute").expect,
            Expectation::Key("micMute".into())
        );
        assert_eq!(
            Command::new("micMute on").expect,
            Expectation::Key("micMute".into())
        );
        assert_eq!(
            Command::new("setBlock 1F 00000001").expect,
            Expectation::Block(0x1F)
        );
        assert_eq!(Command::new("getSN").expect, Expectation::NextLine);
        assert!(matches!(
            Command::new("getSampleRate").expect,
            Expectation::AllKeys(_)
        ));
    }

    #[test]
    fn simple_key_reply_completes() {
        let mut c = Correlator::new();
        let id = c.submit(Command::new("inputGain"));
        assert!(
            matches!(route(&mut c, "inputGain=27dB"), Routed::Complete { id: i, .. } if i == id)
        );
        assert_eq!(c.in_flight(), 0);
    }

    #[test]
    fn multi_line_reply_collects_all_keys() {
        let mut c = Correlator::new();
        let id = c.submit(Command::new("getSampleRate"));
        assert_eq!(route(&mut c, "CurrentRate=44100"), Routed::Partial(id));
        assert_eq!(route(&mut c, "outDepth=0"), Routed::Partial(id));
        match route(&mut c, "inDepth=0") {
            Routed::Complete { replies, .. } => assert_eq!(replies.len(), 3),
            other => panic!("expected completion, got {other:?}"),
        }
    }

    #[test]
    fn unsolicited_panel_change_is_a_push() {
        let mut c = Correlator::new();
        c.submit(Command::new("inputGain"));
        // Touch panel mute while a gain read is in flight.
        assert_eq!(
            route(&mut c, "micMute=on"),
            Routed::Push(parse_line("micMute=on"))
        );
        assert_eq!(c.in_flight(), 1);
    }

    #[test]
    fn bare_lines_go_to_next_line_requests() {
        let mut c = Correlator::new();
        c.submit(Command::new("micMute"));
        let sn = c.submit(Command::new("getSN"));
        assert!(
            matches!(route(&mut c, "00000000000000000000"), Routed::Complete { id, .. } if id == sn)
        );
        assert_eq!(c.in_flight(), 1);
    }

    #[test]
    fn blocks_match_by_id_including_not_valid() {
        let mut c = Correlator::new();
        let a = c.submit(Command::new("getBlock 19"));
        let b = c.submit(Command::new("getBlock 7E"));
        assert!(
            matches!(route(&mut c, "block 7E Not valid"), Routed::Complete { id, .. } if id == b)
        );
        assert!(
            matches!(route(&mut c, "block 19 00000000"), Routed::Complete { id, .. } if id == a)
        );
    }

    #[test]
    fn no_such_command_completes_the_named_request() {
        let mut c = Correlator::new();
        c.submit(Command::new("micMute"));
        let bogus = c.submit(Command::new("bogusCmd"));
        match route(&mut c, "No such command: bogusCmd") {
            Routed::Complete { id, replies } => {
                assert_eq!(id, bogus);
                assert!(first_error(&replies).is_some());
            }
            other => panic!("expected completion, got {other:?}"),
        }
        assert_eq!(c.in_flight(), 1);
    }

    #[test]
    fn cancel_drops_request() {
        let mut c = Correlator::new();
        let id = c.submit(Command::new("dspMode"));
        assert_eq!(c.cancel(id), Some(vec![]));
        assert_eq!(c.in_flight(), 0);
    }
}
