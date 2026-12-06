# Contributing

forge's product is `flake.lib` (`lib/`). The root `flake.nix` is the check harness: it instantiates the recipes against `fixture/` and asserts names, versions and `drvPath`s.

## Layout

- `lib/` — the recipes a project calls as `forge.lib`.
- `fixture/` — a Cargo workspace (`crate/tool`, a CLI whose stub `--generate <kind>` prints `tool generated <kind>` for every kind its `[package.metadata.np] generate` lists; `crate/declared`, a CLI that declares `linux-x86_64` and `darwin-aarch64` under `[package.metadata.np] targets` in its `Cargo.toml`, and `generate` kinds it answers badly (nothing for `man`, exit 1 for `complete-bash`); `crate/shared`, a library) and a bun workspace (`package/api`, a backend; `package/shared`, a library). `fixture/invalid/crate/` holds manifests outside the workspace whose declarations `lib.rust.cli` refuses, and (`desktop-*`) desktop apps whose declarations `lib.rust.desktop` refuses or, without an `identifier`, builds only off macOS. `fixture/desktop/` is a second Cargo workspace: `crate/app`, a stand-in desktop app marked by `[package.metadata.np.desktop]` (title `Forge Café Demo`, 15 characters in 16 bytes, and an identifier) with an `icon.png`, that needs no window toolkit, `crate/cli`, a CLI, and `crate/library`, a library both depend on.
- `piece/forge/` — the releasable piece: `piece.toml`, and notes under `release/`.
- `flake.nix` — `checks` for each system in `systems`, plus `packages.forge` and empty `legacyPackages.npRelease.forge.targets` so `np release` can publish the note. `nixpkgs` here serves the checks, the formatter and fenix; a project passes its own `pkgs`.
- `.github/workflows/` — `check.yml` for the harness; `release.yml` and `release-piece.yml` are the reusable release workflows a project calls at the forge tag it pins. This repository dispatches `release.yml` locally.

## Checks

`nix flake check` builds `fixture/` through the recipes on the runner's system: the CLI runs and its prefix holds `bin/tool` and its generated man page and completions at nixpkgs' paths, `declared`'s generation fails naming `man` and `complete-bash`, the CLI with declared files (on `x86_64-linux` and `aarch64-darwin`) holds a helper executable and a copied directory without symlinks; the libraries build, and the backend's bundle prints its greeting. The release targets (every target for `tool`, the manifest's for `declared`, an explicit `targets` argument over the manifest's, the refused `targets` and `generate` declarations, and the `files` that `rust.cli` refuses: a missing or unknown target key, a bad path, a path on, under or above `bin/tool`, a generated file or another declared path, an entry that is not a source), a web's backend URLs, the tools and (on `x86_64-linux`) the images are evaluated, not built. So is the window recipe, for `aarch64-darwin` and `x86_64-linux` from any host: without a desktop app the shared builds are the dependency build of `commonArgs` and the package built on it; with one they build `--workspace --exclude app`, every sibling uses them, none takes a window input, `rust.cli` refuses the app, and the carrier holds each system's lists. `rust-window-artefacts` builds `fixture/desktop/`'s shared builds and finds the CLI and library compiled and the app not, where the same build without the exclusion compiles it. `rust-desktop` evaluates `lib.rust.desktop` for both systems from any host: each system releases its one target; the app builds on artefacts of its own with the window's inputs, on macOS joined with `portableDarwin`'s; the Linux skeleton's `native` values and the Linux run path; every refused manifest (a non-table key, a missing, long or forbidden title, a bad identifier, `generate`, a CLI target), refused `files` and refused recipe; the identifier required on macOS only; and an empty `package` off-target. `rust-desktop-skeleton` (on `x86_64-linux` and `aarch64-darwin`, assembled with the host's tools) holds the Linux entry, the 512x512 icon and the declared files. On `aarch64-darwin`, `rust-desktop-bundle` builds the bundle and checks every plist key, `MacOS/` holding the app alone, a Mach-O helper in `Helpers/` that runs, no symlink and only system libraries in `otool -L`, and the package around it; `rust-desktop-misplaced` shows the bundle step failing on Mach-O code in `Resources/`, a script in `Helpers/` and a folder in `Helpers/`; `release-inspect-desktop` seals copies of the bundle with the release job's `codesign` line and runs the release inspector on them: the bundle passes, and a second entry beside it, a missing `Info.plist` key, a helper linking the store's zlib, Mach-O code in `Contents/libexec/`, a second file in `MacOS/`, a seal broken after sealing and a helper built for macOS 15 each fail it with their own one problem; the CLI's prefix still passes as kind `cli`, and a desktop app is refused for `windows-x86_64`. It runs macOS's own `codesign` and `plutil`, as the runner does, so it needs a builder whose sandbox is off or relaxed. On `x86_64-linux`, `rust-desktop-linux` builds the Nix package and finds the run path, the entry and the icon; `release-inspect-linux-desktop` merges a stand-in binary (the app's Nix build given the system's interpreter and no run path) into the Linux skeleton as the release job does, finds the documented layout, and runs the release inspector with the target's glibc floor and `NEEDED` list: the prefix passes, and the store's interpreter, a run path, a `GLIBC_2.38` reference, an unlisted `NEEDED` library, a store path in the binary, a missing icon and a dynamic executable in `libexec/` each fail it with their own one problem, and the Linux form without its two arguments is refused. The Linux checks need an `x86_64-linux` builder. The prebuilt tools np pins are the exception: on `x86_64-linux` and `aarch64-darwin`, SurrealDB and the Supabase CLI are built from np's pins and run (`surreal version`, `supabase --version`).

CI is Ubuntu. After `nix flake check` it evaluates `checks.<system>.rust-release-targets` for every system the flake names, so the Linux table (`linux-x86_64`, `windows-x86_64`) and the Darwin table (`darwin-aarch64`, `darwin-x86_64`) both instantiate. Packing those archives is `np release` on a consumer: the job copies each target's prefix, seals a desktop app's bundle, runs `lib.release.inspect` from the consumer's locked forge on every file in it (README, Release), and packs it whole. It runs no CLI; it starts a desktop app once from the packed archive (the bundle in the macOS job, the Linux archive on a fresh runner under Xvfb), which no check here does. A desktop app's Linux binary is built by the release job itself, outside Nix on the `ubuntu-22.04` runner, so only a dispatched release proves that build, its inspection and its start end to end. `x86_64-darwin` is not a system: nixpkgs unstable no longer instantiates it; the Intel Mac archive is `darwin-x86_64` on Apple Silicon.

## Versions

The releasable piece is `piece/forge/piece.toml`. `np release draft forge <level>` bumps that version and writes `piece/forge/release/vX.Y.Z/note.md`. The Git tag is `vX.Y.Z`. A release publishes that note; it ships no archives. np pins the tag in the input it emits. A project's `.github/workflows/release.yml` calls this repository's `release.yml` at that same tag (`uses: noosphere-works/forge/.github/workflows/release.yml@<tag>`). `release-piece.yml` stays here: a relative `uses:` inside the called workflow resolves to this repository at that ref. `actions/checkout` in those jobs checks out the calling project.

The release workflows take one secret, `NP_GIT_TOKEN`, optional (README, Release). `release.yml` declares it, uses it in `plan` and passes only it to `release-piece.yml`, which uses it in `build` and `binary` and never in `publish`. A step that runs Nix on the project sets it, when it is not empty, as git's env config (`GIT_CONFIG_COUNT`, a `url.<token URL>.insteadOf` rewrite) and as `NIX_CONFIG`'s `access-tokens`, then unsets the variable. Both are needed: Nix's git fetcher (crane's `builtins.fetchGit` of a cargo git dependency) ignores `access-tokens`, and the `github:` fetcher ignores git's config. This repository has no such secret, so its own dispatch runs without it. On Linux runners, the `build` and `binary` jobs first delete preinstalled toolchains no forge job uses (dotnet, Android, GHC, Swift, Boost, the hosted tool cache) so crane's dependency build has the disk to finish; macOS runners skip that step.

## Toolchain pin

fenix does not follow `nixpkgs`: its toolchain paths must stay the ones nix-community.cachix.org serves. Move the fenix input only to a revision that cache has built (its `stable.rustc-unwrapped` narinfo answers 200), or every consumer assembles the toolchain again.

## Release inspector

`release-piece.yml` builds the inspector from the released commit, with the forge its project pins, from a recipe it writes to `$RUNNER_TEMP/inspect.nix` (`FLAKE` is `git+file://<checkout>?rev=<sha>&shallow=1`, `SYSTEM` the runner's), then runs it on a writable copy of the target's prefix:

```sh
inspector=$(nix build --impure --expr "import \"$RUNNER_TEMP/inspect.nix\"" --no-link --print-out-paths)
"$inspector/bin/forge-release-inspect" "$TARGET" "$prefix" "$PIECE" "$KIND"
```

To try it on a prefix by hand: `nix build --impure --expr 'let forge = builtins.getFlake (toString ./.); in forge.lib.release.inspect { pkgs = forge.inputs.nixpkgs.legacyPackages.${builtins.currentSystem}; }'` from this repository, then `result/bin/forge-release-inspect <target> <prefix> <piece> <kind>`. A desktop app's bundle is sealed first, as the job seals it: `codesign --force --sign - --timestamp=none <prefix>/<Title>.app`.

## Image workflow

np's image workflow builds `lib.image` from the released commit, with the forge its project pins:

```sh
nix build --impure --expr '
  let flake = builtins.getFlake (builtins.getEnv "FLAKE"); in
  flake.inputs.forge.lib.image {
    inherit flake;
    piece = builtins.getEnv "PIECE";
    kind = builtins.getEnv "KIND";
    port = builtins.getEnv "PORT";
    site = builtins.getEnv "SITE";
  }'
```
