## Summary

Every release and check job now runs on a runner the project names, such
as Blacksmith's, and never on a GitHub-hosted label: each runner is its
input or, when that is empty, the caller's `NP_*` Actions variable. A
desktop app's Linux build and start get a runner of their own,
`linux_desktop_runner` / `NP_LINUX_DESKTOP_RUNNER`, checked against the
binary's glibc floor. Linux dev binaries find the window libraries through
their own run path instead of `LD_LIBRARY_PATH`.

## Changes

- Recipes:
  - On `x86_64-linux`, `window.devInputs` carries a setup hook
    (`lib/rust/window-run-path.sh`) that appends
    `-C link-arg=-Wl,-rpath,<window libraries>` to
    `CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS`, so the app, a
    `bevy/dynamic_linking` dylib and the tests cargo links in the dev shell
    find the libraries their window opens through their own DT_RUNPATH.
  - `window.runEnvironment` keeps only `VK_DRIVER_FILES` on Linux: an
    `LD_LIBRARY_PATH` of store libraries was inherited by every host program
    a window process or a test started (xauth, xdotool, xdpyinfo), which
    then loaded libraries built against Nix's glibc and failed.
  - `window.engines.<engine>.runPath` is each engine's library path (`""` on
    `aarch64-darwin`); `rust.desktop`'s Linux build adds it with patchelf
    as before, so its derivation is unchanged.
  - `passthru.native` no longer names a runner (`ubuntu-22.04`,
    `windows-2025`); it keeps `glibc` (`2.35`), the Linux desktop binary's
    floor.
- Release jobs:
  - `release.yml`, `release-piece.yml` and `check.yml` name no
    GitHub-hosted runner. Each runner is its input or, when that is empty,
    the caller's Actions variable: `linux_runner` / `NP_LINUX_RUNNER`
    (`plan`, `build`, `publish` and every Linux target but a desktop
    app's), `macos_runner` / `NP_MACOS_RUNNER`, `windows_runner` /
    `NP_WINDOWS_RUNNER`, and the new `linux_desktop_runner` /
    `NP_LINUX_DESKTOP_RUNNER`. A called workflow reads its caller's
    variables; forge's own dispatch passes no inputs and reads this
    repository's.
  - `plan` refuses a piece whose darwin, Windows or Linux desktop targets
    need a runner that is empty, naming the input and the variable.
    `release-piece.yml`'s `linux_runner` is required.
  - A desktop app's `linux-x86_64` build and start run on
    `linux_desktop_runner`. The `binary` job fails before the build when
    the runner's glibc (`getconf GNU_LIBC_VERSION`) is not the target's
    floor, so a runner on a newer Ubuntu fails loudly; the inspector still
    refuses a binary needing a newer `GLIBC_` version.
  - `check.yml` runs on the organisation's `NP_LINUX_RUNNER`.
- README and CONTRIBUTING: the run path, the runners table, and that the
  runners are required.

## Upgrading

- Projects take the recipes when their forge input moves:
  `np nix flake update forge`.
- Projects take the release jobs when `np check --fix` moves their release
  stub to `@v0.1.23`.
- Move a project's forge lock and its release stub together: a `@v0.1.22`
  stub with a forge lock past v0.1.22 refuses desktop apps at `plan`,
  since the target no longer names its runner.
- Runners, read from the caller's GitHub settings. Every runner variable a
  release needs is now required: an empty one is refused at `plan`, naming
  the input and the variable (an empty `NP_LINUX_RUNNER` fails the run
  before `plan` starts).

| Setting | Kind | Holds |
| --- | --- | --- |
| `NP_LINUX_RUNNER` | variable | The Linux runner (`linux_runner`), e.g. `blacksmith-8vcpu-ubuntu-2404`: `plan`, `build`, `publish`, every Linux target but a desktop app's, and forge's own `check` |
| `NP_MACOS_RUNNER` | variable | The macOS runner (`macos_runner`), e.g. `blacksmith-6vcpu-macos-15`: every darwin target |
| `NP_WINDOWS_RUNNER` | variable | The Windows runner (`windows_runner`), e.g. `blacksmith-8vcpu-windows-2025`: a desktop app's Windows compile and start |
| `NP_LINUX_DESKTOP_RUNNER` | variable | New. The runner for a desktop app's Linux build and start (`linux_desktop_runner`): x86_64, with the target's glibc floor, `blacksmith-8vcpu-ubuntu-2204` for 2.35 |
| `NP_FREE_RUNNER_DISK` | variable | `true` to delete the Linux runner's preinstalled toolchains first; optional |

## Validation

- The window run path changed only the `x86_64-linux` dev shells of the
  projects with a desktop app: every package, release target and macOS
  shell kept its derivation path. The Bevy fixture's tests ran green on
  Linux, a host program (xdpyinfo) started under the window's
  environment, and it failed on glibc with the old `LD_LIBRARY_PATH`.
- The runner change left 28 derivation paths identical. The Bevy fixture
  released green with every job on a Blacksmith runner (Linux desktop
  build and start on `blacksmith-8vcpu-ubuntu-2204`, glibc 2.35). `plan`
  refused an empty runner, the `binary` job refused a runner on Ubuntu
  24.04, and the inspector refused a binary needing `GLIBC_2.38`.

## Previous Release

v0.1.22
