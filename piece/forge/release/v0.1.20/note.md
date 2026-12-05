## Summary

forge's Rust toolchain moves from rustc 1.99.1 to 1.100.1, the release
current gpui needs. A project's `np check` may report new clippy findings
after moving to this release.

## Changes

- The fenix input moves from 2026-10-26 to 2026-12-05: rustc 1.99.1 →
  1.100.1, clippy 0.1.99 → 0.1.100, for the dev shell, the build toolchain
  and the Windows target alike. No other input changes.

## Validation

- `nix flake check` passes on `aarch64-darwin` (11 checks), and
  `checks.{x86_64-linux,aarch64-darwin}.rust-release-targets` evaluate.

## Previous Release

v0.1.19
