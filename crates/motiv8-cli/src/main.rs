//! `motiv8` command-line tool. Subcommands (status, get, set, watch, identify) land in Phase 2.

use clap::Parser;

#[derive(Parser)]
#[command(name = "motiv8", version = motiv8_core::VERSION, about = "Control a Shure MV7 from the terminal")]
struct Cli {}

fn main() {
    let _cli = Cli::parse();
    println!("motiv8 {}", motiv8_core::VERSION);
}
