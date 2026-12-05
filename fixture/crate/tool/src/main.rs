//! The fixture's CLI: `tool --version` prints its name and version, and
//! `tool --generate <kind>` prints a stub of each kind its manifest lists.

use std::env;

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match args.as_slice() {
        ["--version"] => println!(
            "{}",
            shared::version_line(env!("CARGO_PKG_NAME"), env!("CARGO_PKG_VERSION"))
        ),
        ["--generate", kind] => println!("tool generated {kind}"),
        _ => {
            eprintln!("usage: tool --version");
            std::process::exit(2);
        }
    }
}
