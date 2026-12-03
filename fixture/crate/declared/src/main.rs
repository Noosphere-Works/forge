//! The fixture's second CLI: it declares its release targets in its
//! manifest, and kinds to generate that it answers badly: `--generate man`
//! prints nothing, `--generate complete-bash` exits 1, and only
//! `--generate complete-zsh` prints its text.

use std::env;

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match args.as_slice() {
        ["--generate", "man"] => {}
        ["--generate", "complete-zsh"] => println!("#compdef declared"),
        ["--generate", _] => std::process::exit(1),
        _ => println!("declared"),
    }
}
