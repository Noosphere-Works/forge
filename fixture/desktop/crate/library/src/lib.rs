//! The library the desktop app and the CLI share.

/// The line a binary called `name` prints.
#[must_use]
pub fn greeting(name: &str) -> String {
    format!("hello from {name}")
}
