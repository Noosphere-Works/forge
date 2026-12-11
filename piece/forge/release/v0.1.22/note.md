## Summary

forge builds, releases and deploys Bevy apps, crates whose
`[package.metadata.np.desktop]` sets `engine = "bevy"`: a macOS `.app`
bundle for `darwin-aarch64`, install prefixes for `linux-x86_64` and
`windows-x86_64`, and a web site, served by the new `bevy-web` image kind.
The release jobs gain a Windows compile and start and a web target, and
`release.yml` takes a `windows_runner` input for the Windows jobs.

## Changes

- Recipes:
  - `lib.rust.bevy { workspace, crate }` returns `{ package, release }`.
    `package` is the web build on every system: `wasm32-unknown-unknown`
    in the `bevy-web-release` profile, bound by the locked wasm-bindgen
    CLI, shrunk by `wasm-opt -Os`, laid out as `client/` with the crate's
    `web/` files, `assets/`, and brotli and gzip copies of the glue and
    the wasm. `release.targets` holds `darwin-aarch64` (the bundle around
    a portable `bevy-release` build, assets under
    `Contents/Resources/assets`), `linux-x86_64` and `windows-x86_64`
    (prefixes whose binaries the release job builds from
    `passthru.native`) and `web`. It refuses at evaluation, naming the
    manifest, a crate without the key or with another engine, a bad or
    missing `title` or `identifier`, `[package.metadata.np]` `targets`,
    `files` or `generate`, and a crate folder without `icon.png` or
    `web/index.html`. Every Bevy build remaps vendored crates to
    `/cargo/vendor`, so no binary names the store.
  - `lib.rust.workspace` reads each desktop app's `engine` ("bevy", else
    gpui). `window.engines` holds each engine's build inputs and run
    environment; `window.devInputs` and `window.runEnvironment` carry the
    union of the engines present. With a Bevy app, `toolchain` adds the
    `wasm32-unknown-unknown` std and `rust.wasmBindgen` is the
    wasm-bindgen CLI matching `Cargo.lock`; when that version is not
    packaged, or the lock names none or several, it is a stand-in that
    prints the reason and the fix and exits 1, and
    `release.refusal` carries the same message.
  - `rust.desktop` builds with gpui's inputs alone and refuses a Bevy
    crate, naming `rust.bevy`; `rust.cli`, `rust.backend` and
    `rust.library` name `rust.bevy` for a Bevy app.
  - A Bevy app's `linux-x86_64` package lists are the ones its release
    measures (no `libxkbcommon-dev` at build, no `libxrandr2` at run
    time); its `windows-x86_64` allowed DLLs add
    `api-ms-win-core-winrt-l1-1-0.dll`, `pdh.dll`, `powrprof.dll`,
    `psapi.dll` and `uiautomationcore.dll`, all shipped with Windows 10
    and 11.
  - `lib/rust.nix` is split into `lib/rust/` (`default.nix`, `cli.nix`,
    `backend.nix`, `library.nix`, `desktop/{default,gpui,bevy}.nix`).
    `lib.rust` exports the same attributes, and every existing derivation
    evaluates to the same path.
- Image: `lib.image` gains kind `bevy-web`: static-web-server on
  `client/` with no page fallback, `Cache-Control: no-cache` on every
  file (asset names stay the same across releases) and precompressed
  files served.
- Release jobs:
  - `plan` refuses a desktop piece whose `npRelease.<piece>.refusal` is
    set, before any build.
  - A target whose `passthru.native.os` is `windows` gets a `windows` job:
    rustup installs the dev shell's rustc release, the job refuses a
    rustc whose commit differs, and cargo builds the `.exe` with
    `--locked`, reading private git dependencies through `NP_GIT_TOKEN`.
  - `binary` accepts the web target and the `.exe` (placed at
    `bin/<piece>.exe`).
  - Every start runs with `NO_COLOR=1` and fails on the target's failure
    patterns (`panicked at` by default). The Windows start runs the `.exe`
    on WARP with `PATH` cut to Windows' own folders; the Linux start
    prints the packages of the libraries the app loaded. Starts run after
    a skipped compile.
  - `release.yml` takes `windows_runner`: when set, `plan` gives it to
    every Windows target; empty keeps the runner the target names
    (`windows-2025`).
  - Jobs are named by piece: `<piece> · build`,
    `<piece> · compile <target>`, `<piece> · <target>`,
    `<piece> · start <target>` and `<piece> · publish`.
- Inspector: `forge-release-inspect` judges a desktop app's
  `windows-x86_64` prefix (a GUI-subsystem PE32+ `.exe` importing only
  allowed DLLs, no other PE file) and a web site (page, glue, a wasm with
  the WebAssembly magic, no native code, no `/nix/store` anywhere), and
  prints what a desktop binary links.
- README: the engines, the per-engine lists, `wasmBindgen`, and how a
  desktop app's `files` name another system's release
  (`inputs.self.legacyPackages.${system}.npRelease.<piece>.targets.${target}`).

## Upgrading

- Projects take the recipes when their forge input moves:
  `np nix flake update forge`.
- Projects take the release jobs when `np check --fix` moves their release
  stub to `@v0.1.22`.
- Runners, read from the caller's GitHub settings (all optional):

| Setting | Kind | Holds |
| --- | --- | --- |
| `NP_LINUX_RUNNER` | variable | Linux runner label; empty means `ubuntu-latest`. A desktop app's `linux-x86_64` build and start stay on `ubuntu-22.04`, the glibc floor |
| `NP_MACOS_RUNNER` | variable | macOS runner label; empty means `macos-15` |
| `NP_WINDOWS_RUNNER` | variable | New. Runner label for a desktop app's Windows compile and start, passed as `windows_runner`; empty means the runner its target names (`windows-2025`) |
| `NP_FREE_RUNNER_DISK` | variable | `true` to delete the Linux runner's preinstalled toolchains first |

## Validation

- Every push since v0.1.21 evaluated console, noema, protocol and the Bevy
  fixture to identical derivation paths.
- The Bevy fixture (a Bevy game, a CLI and a gpui app) released green on
  forge `main` at 93d7996c on GitHub's runners and twice at 99f0f6d3 on
  Blacksmith runners with an R2 cache: each Bevy native started (Windows
  on WARP, Linux on lavapipe, macOS on the paravirtual GPU) and the web
  site was served. `plan` refused a held release, and the inspector
  refused doctored Windows and web prefixes.

## Previous Release

v0.1.21
