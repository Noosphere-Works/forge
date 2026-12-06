## Summary

forge builds and releases desktop apps, crates whose manifest has
`[package.metadata.np.desktop]`: a macOS `.app` bundle for `darwin-aarch64`
and an install prefix for `linux-x86_64`. Shared Rust builds leave desktop
members out, and the flake checks other than SurrealDB and Supabase are
removed.

## Changes

- `lib.rust.workspace` gains `window`: `members` (the workspace's desktop
  members), `devInputs` (the inputs a window needs, for the dev shell's
  `inputsFrom`) and `runEnvironment` (what a window process needs to start).
  When a workspace has desktop members, `cargoArtifacts` and
  `defaultPackage` build `--workspace` with an `--exclude` for each, so no
  other piece compiles a window toolkit, and a root `default-members` no
  longer narrows them.
- `lib.rust.desktop { workspace, crate, targets ? null, files ? { } }`
  returns `{ package, release.targets }`. `darwin-aarch64` is
  `<title>.app` (`Info.plist`, `MacOS/<crate>`, `AppIcon.icns` from
  `icon.png`, declared files under `Helpers/`, `Frameworks/` and
  `Resources/`), left unsealed by Nix; `linux-x86_64` is the prefix's
  launcher entry, icon and declared files, with `passthru.native`
  describing the binary's build outside Nix. The manifest key needs
  `title`, and `identifier` when the piece targets `darwin-aarch64`.
- `release.yml` and `release-piece.yml` release kind `desktop`:
  - macOS: built in Nix, sealed ad hoc with the runner's
    `codesign --force --sign - --timestamp=none`, inspected, packed as
    `./<Title>.app`, then unpacked and started with `open`; it must still
    run after 20 s with no `panicked at` in its output.
  - Linux: built natively on `ubuntu-22.04` with the flake's toolchain and
    the runner's `cc` and libraries, so the binary needs glibc 2.35 at
    most; inspected (position-independent, the system loader, no
    `RUNPATH`, only the listed `NEEDED` libraries, no `/nix/store`
    string), packed, then started on a fresh runner under Xvfb, where a
    window must appear within 20 s.
- The release inspector takes the kind,
  `forge-release-inspect <target> <prefix> <piece> <kind>`, and applies the
  desktop rules above to kind `desktop`.
- `rust.cli`, `rust.backend` and `rust.library` refuse a desktop crate,
  naming it.
- The flake's checks are SurrealDB and the Supabase CLI only; every other
  check and the Rust and TypeScript fixtures they built are removed.
- Desktop releases are not signed with a Developer ID or notarised. A macOS
  archive downloaded through a browser carries quarantine, so its first
  start needs "Open Anyway" in System Settings, Privacy & Security; the ad
  hoc identity changes with each build, so macOS asks for privacy
  permissions again after each update.
- A Linux desktop app needs its run-time packages installed (on Ubuntu,
  `libxkbcommon0 libxkbcommon-x11-0 libxcb1 libvulkan1 libwayland-client0
  libx11-xcb1 libegl1`) and fonts; a system without fonts shows the window
  without text. Extract the archive into `~/.local` and keep
  `~/.local/bin` on the session's `PATH`, so the launcher entry's
  `Exec=<piece>` finds it.

## Validation

- `nix flake check` passes on `aarch64-darwin` (2 checks: SurrealDB and the
  Supabase CLI), and on `x86_64-linux` in CI on the branch head before
  this release change.

## Previous Release

v0.1.20
