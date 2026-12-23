## Summary

forge builds and releases Odin command-line tools, and a desktop app's Linux
floor is now glibc 2.39, Ubuntu 24.04's.

## Changes

- Recipes: `lib.odin.cli` builds the Odin tool in `odin/<name>` from that
  folder alone, at the version its `piece.toml` declares. It releases for
  `linux-x86_64`, a static binary, and `darwin-aarch64`, linked against
  macOS's own libraries.
- Desktop apps: the Linux floor moves from glibc 2.35 to 2.39. The Linux
  target is built and started on an Ubuntu 24.04 runner, and the release
  refuses a runner with any other glibc.
- Desktop apps: a Bevy app's Linux run-time packages name `libasound2t64`,
  since `libasound2` is a virtual name on 24.04 that apt refuses to install.

## Validation

- `nix flake check` on `x86_64-linux`, and its `odin` check on
  `aarch64-darwin`. That check builds a tool and runs it, and on Linux holds
  its static release binary to the release inspector.
- An Odin project np emits builds through this forge on `aarch64-darwin`, and
  the binary runs.
- Not verified here: a dispatched release of an Odin tool, and a desktop
  app's Linux build on a 24.04 runner.

## Previous Release

v0.1.27
