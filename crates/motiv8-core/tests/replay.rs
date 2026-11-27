//! End-to-end: commands go through the simulated transport, replies come back as
//! raw reports and flow through framing, parsing, correlation and the state cache.

use motiv8_core::correlate::{Command, Correlator, Routed};
use motiv8_core::device::{Gain, Mode, MonitorMix, Mv7State, Position, Tone};
use motiv8_core::protocol::{LineFramer, encode_command, parse_line};
use motiv8_core::sim::{MV7_TRANSCRIPT, SimTransport, parse_transcript};
use motiv8_core::transport::Transport;
use std::time::Duration;

fn drain(
    t: &mut SimTransport,
    framer: &mut LineFramer,
    c: &mut Correlator,
    state: &mut Mv7State,
) -> Vec<Routed> {
    let mut routed = Vec::new();
    while let Some(report) = t.read_report(Duration::ZERO).unwrap() {
        for line in framer.push_report(&report) {
            let reply = parse_line(&line);
            state.apply(&reply);
            routed.push(c.on_reply(reply));
        }
    }
    routed
}

#[test]
fn every_captured_command_completes_without_stray_pushes() {
    let mut t = SimTransport::default();
    let (mut framer, mut c, mut state) =
        (LineFramer::new(), Correlator::new(), Mv7State::default());

    // `help` is a multi-line listing meant for humans; the CLI reads it raw.
    let commands: Vec<String> = parse_transcript(MV7_TRANSCRIPT)
        .into_iter()
        .map(|(cmd, _)| cmd)
        .filter(|cmd| cmd != "help")
        .collect();

    // Pipeline every command before reading anything back.
    for cmd in &commands {
        t.write_report(&encode_command(cmd).unwrap()).unwrap();
        c.submit(Command::new(cmd.as_str()));
    }
    let routed = drain(&mut t, &mut framer, &mut c, &mut state);

    let pushes: Vec<_> = routed
        .iter()
        .filter(|r| matches!(r, Routed::Push(_)))
        .collect();
    assert!(pushes.is_empty(), "replies misrouted as pushes: {pushes:?}");
    assert_eq!(c.in_flight(), 0, "requests left waiting");

    assert_eq!(state.pkg_version.as_deref(), Some("1.2.19"));
    assert_eq!(state.input_gain, Gain::from_steps(18));
    assert_eq!(state.headphone_volume_db, Some(-5));
    assert_eq!(
        state.mode,
        Some(Mode::AutoLevel {
            position: Position::Far,
            tone: Tone::Natural
        })
    );
    assert_eq!(state.monitor_mix, Some(MonitorMix::MIDPOINT));
    assert_eq!(state.limiter, Some(true));
    assert_eq!(state.sample_rate, Some(44100));
}

#[test]
fn panel_change_during_request_is_reported_as_push() {
    let mut t = SimTransport::default();
    let (mut framer, mut c, mut state) =
        (LineFramer::new(), Correlator::new(), Mv7State::default());

    t.write_report(&encode_command("inputGain").unwrap())
        .unwrap();
    c.submit(Command::new("inputGain"));
    t.press_panel("micMute", "on");

    let routed = drain(&mut t, &mut framer, &mut c, &mut state);
    assert!(matches!(routed[0], Routed::Complete { .. }));
    assert_eq!(routed[1], Routed::Push(parse_line("micMute=on")));
    assert_eq!(state.mic_mute, Some(true));
}
