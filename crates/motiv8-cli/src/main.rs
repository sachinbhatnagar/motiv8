//! `motiv8`: control a Shure MV7 from the terminal.

use clap::{Parser, Subcommand};
use motiv8_core::device::{
    Compressor, Eq, Mode, Mv7State, Position, SETTING_NAMES, Tone, parse_setting,
};
use motiv8_core::manager::{Backend, HidBackend, Manager, ManagerEvent};
use motiv8_core::protocol::Reply;
use motiv8_core::session::Session;
use std::process::ExitCode;
use std::sync::Arc;
use std::sync::mpsc;

#[derive(Parser)]
#[command(name = "motiv8", version = motiv8_core::VERSION, about = "Control a Shure MV7 from the terminal")]
struct Cli {
    /// Serial number of the mic to use when several are connected.
    #[arg(long, global = true)]
    serial: Option<String>,
    #[command(subcommand)]
    command: Cmd,
}

#[derive(Subcommand)]
enum Cmd {
    /// List connected MV7s.
    List,
    /// Show every setting of the selected mic.
    Status,
    /// Change a setting, e.g. `motiv8 set mode far-dark` or `motiv8 set mix 13`.
    Set {
        /// Setting name (run `motiv8 settings` for the list).
        name: String,
        value: String,
    },
    /// List the settings `set` accepts.
    Settings,
    /// Flash the mic's LEDs.
    Identify,
    /// Print live changes, including touch-panel taps, until Ctrl-C.
    Watch,
    /// Send raw protocol text and print the reply lines (expert use).
    Raw {
        #[arg(required = true, trailing_var_arg = true)]
        words: Vec<String>,
    },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    match run(cli) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("motiv8: {e}");
            ExitCode::FAILURE
        }
    }
}

fn run(cli: Cli) -> Result<(), String> {
    match cli.command {
        Cmd::Settings => {
            for (name, help) in SETTING_NAMES {
                println!("{name:<11} {help}");
            }
            Ok(())
        }
        Cmd::List => {
            for (serial, session) in connect_all()? {
                let s = session.state();
                println!("{serial}  pkg {}", s.pkg_version.as_deref().unwrap_or("?"));
            }
            Ok(())
        }
        Cmd::Status => {
            let session = select(cli.serial.as_deref())?;
            print_status(&session.refresh().map_err(|e| e.to_string())?);
            Ok(())
        }
        Cmd::Set { name, value } => {
            let setting = parse_setting(&name, &value)?;
            let session = select(cli.serial.as_deref())?;
            session.set(setting).map_err(|e| match e {
                motiv8_core::session::SessionError::Device(
                    motiv8_core::protocol::DeviceError::Locked,
                ) if name == "gain" => {
                    "gain is controlled by Auto Level; switch to `mode manual` first".to_string()
                }
                e => e.to_string(),
            })?;
            println!("{name} = {value}");
            Ok(())
        }
        Cmd::Identify => select(cli.serial.as_deref())?
            .identify()
            .map_err(|e| e.to_string()),
        Cmd::Raw { words } => {
            let session = select(cli.serial.as_deref())?;
            for reply in session
                .request(&words.join(" "))
                .map_err(|e| e.to_string())?
            {
                println!("{}", raw_line(&reply));
            }
            Ok(())
        }
        Cmd::Watch => watch(),
    }
}

/// Opens every connected mic and reads its serial number.
fn connect_all() -> Result<Vec<(String, Session)>, String> {
    let mut backend = HidBackend::new().map_err(|e| e.to_string())?;
    let mut out = Vec::new();
    for path in backend.scan() {
        let transport = backend
            .open(&path)
            .map_err(|e| format!("open {path}: {e}"))?;
        let session = Session::open(transport, Box::new(|_| {}));
        session.request("serialNum").map_err(|e| e.to_string())?;
        session.request("pkgVersion").map_err(|e| e.to_string())?;
        if let Some(serial) = session.state().serial {
            out.push((serial, session));
        }
    }
    if out.is_empty() {
        return Err("no Shure MV7 found. Is it plugged in over USB?".into());
    }
    Ok(out)
}

fn select(serial: Option<&str>) -> Result<Session, String> {
    let mut all = connect_all()?;
    match serial {
        Some(want) => all
            .into_iter()
            .find(|(s, _)| s.eq_ignore_ascii_case(want))
            .map(|(_, session)| session)
            .ok_or(format!("no MV7 with serial {want}")),
        None if all.len() == 1 => Ok(all.remove(0).1),
        None => Err(format!(
            "{} mics connected; choose one with --serial ({})",
            all.len(),
            all.iter()
                .map(|(s, _)| s.as_str())
                .collect::<Vec<_>>()
                .join(", ")
        )),
    }
}

fn watch() -> Result<(), String> {
    let backend = HidBackend::new().map_err(|e| e.to_string())?;
    let (tx, rx) = mpsc::channel();
    let tx = std::sync::Mutex::new(tx);
    let _manager = Manager::start(
        backend,
        Manager::DEFAULT_POLL,
        Arc::new(move |e| {
            let _ = tx.lock().unwrap().send(e);
        }),
    );
    eprintln!("Watching for MV7 changes. Press Ctrl-C to stop.");
    let mut last: std::collections::HashMap<String, Mv7State> = Default::default();
    for event in rx {
        match event {
            ManagerEvent::Attached { serial, session } => {
                println!("[{serial}] connected");
                last.insert(serial, session.state());
            }
            ManagerEvent::Detached { serial } => {
                println!("[{serial}] disconnected");
                last.remove(&serial);
            }
            ManagerEvent::Changed { serial, state } => {
                let before = last
                    .insert(serial.clone(), state.clone())
                    .unwrap_or_default();
                for (label, old, new) in diff(&before, &state) {
                    if !old.is_empty() {
                        println!("[{serial}] {label}: {old} -> {new}");
                    }
                }
            }
        }
    }
    Ok(())
}

fn status_rows(s: &Mv7State) -> Vec<(&'static str, String)> {
    let opt = |v: Option<String>| v.unwrap_or_else(|| "?".into());
    let oo = |v: Option<bool>| opt(v.map(|b| if b { "on" } else { "off" }.into()));
    let db = |v: Option<i16>| opt(v.map(|d| format!("{d} dB")));
    vec![
        ("Serial", opt(s.serial.clone())),
        (
            "Firmware",
            format!(
                "pkg {} / dsp {} / fw {} / interface {}",
                opt(s.pkg_version.clone()),
                opt(s.dsp_version.clone()),
                opt(s.fw_version.clone()),
                opt(s.interface_id.clone())
            ),
        ),
        ("Mode", opt(s.mode.map(mode_label))),
        ("Mic mute", oo(s.mic_mute)),
        ("Gain", opt(s.input_gain.map(|g| g.to_string()))),
        ("Headphone vol", db(s.headphone_volume_db)),
        (
            "Monitor mix",
            opt(s.monitor_mix.map(|m| format!("{} / 26", m.position()))),
        ),
        ("EQ", opt(s.eq.map(eq_label))),
        ("Compressor", opt(s.compressor.map(comp_label))),
        ("Limiter", oo(s.limiter)),
        ("Panel lock", oo(s.panel_lock)),
        ("LED meter", oo(s.led_meter)),
        ("LED dim", oo(s.led_dim)),
        ("Sample rate", opt(s.sample_rate.map(|r| format!("{r} Hz")))),
    ]
}

fn print_status(s: &Mv7State) {
    for (label, value) in status_rows(s) {
        println!("{label:<14} {value}");
    }
    if s.mode.is_some() && !s.dynamics_editable() {
        println!("\nEQ, compressor and limiter apply in Manual mode only.");
    }
}

fn diff(a: &Mv7State, b: &Mv7State) -> Vec<(&'static str, String, String)> {
    status_rows(a)
        .into_iter()
        .zip(status_rows(b))
        .filter(|((_, x), (_, y))| x != y)
        .map(|((label, x), (_, y))| (label, if x == "?" { String::new() } else { x }, y))
        .collect()
}

fn mode_label(m: Mode) -> String {
    match m {
        Mode::Manual => "Manual".into(),
        Mode::AutoLevel { position, tone } => format!(
            "Auto Level, {} / {}",
            match position {
                Position::Near => "Near",
                Position::Far => "Far",
            },
            match tone {
                Tone::Dark => "Dark",
                Tone::Natural => "Natural",
                Tone::Bright => "Bright",
            }
        ),
    }
}

fn eq_label(e: Eq) -> String {
    match e {
        Eq::Flat => "Flat",
        Eq::HighPass => "High pass",
        Eq::PresenceBoost => "Presence boost",
        Eq::HighPassAndPresenceBoost => "High pass + presence boost",
    }
    .into()
}

fn comp_label(c: Compressor) -> String {
    format!("{c:?}")
}

fn raw_line(reply: &Reply) -> String {
    match reply {
        Reply::Value { key, value } => format!("{key}={value}"),
        Reply::Block { id, data } => format!("block {id:02X} {data:?}"),
        Reply::Ok => "OK".into(),
        Reply::Error(e) => format!("error: {e:?}"),
        Reply::Text(t) => t.clone(),
    }
}
