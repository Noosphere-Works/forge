# Contributing

forge's product is `flake.lib` (`lib/`). The root `flake.nix` is the check harness: it instantiates the recipes against `fixture/` and asserts names, versions and `drvPath`s.

## Layout

- `lib/` — the recipes a project calls as `forge.lib`.
- `fixture/` — a Cargo workspace (`crate/tool`, a CLI whose test runs `git --version` and whose stub `--generate <kind>` prints `tool generated <kind>` for every kind its `[package.metadata.np] generate` lists; `crate/declared`, a CLI that declares `linux-x86_64` and `darwin-aarch64` under `[package.metadata.np] targets` in its `Cargo.toml`, and `generate` kinds it answers badly (nothing for `man`, exit 1 for `complete-bash`); `crate/shared`, a library) and a bun workspace (`package/api`, a backend; `package/shared`, a library). `fixture/invalid/crate/` holds manifests outside the workspace whose declarations `lib.rust.cli` refuses.
- `fixture-notices/` — a second Cargo workspace for the licence notices: `crate/noticed`, a CLI that declares MIT (the root `LICENSE`) and depends on `cfg-if` 1.0.0, which ships its texts, and `pdqselect` 0.1.0, which ships none and gets `license-texts/pdqselect-LICENSE` from `[workspace.metadata.np.license-texts]`. `invalid/` holds copies with a table `lib.rust.cli` refuses, and `walker-test.py` runs the notices walker (`lib/rust/notices.py`) on prepared metadata. It sits outside `fixture/` so the main workspace's source, and every derivation built from it, stays as it is.
- `fixture-release/` — `prefixes.py` writes the release inspector's test prefixes for the piece `tool`: hand-made ELF, PE and Mach-O files (a static or dynamic x86-64 ELF, an aarch64 one, PE32+ and PE32 executables and a DLL with chosen imports, a bare arm64 Mach-O header), a `#!` line or text naming the store, a symlink, missing or empty notices, so the inspector's Linux and Windows rules run on every system without a cross toolchain. `codesign.py` stands in for `codesign -v` in the Darwin check: for an ad-hoc signed thin Mach-O file it checks that the embedded signature exists and ends the file and that every code page matches its CodeDirectory hash, which agrees with Apple's `codesign -v` on signed, re-signed, unsigned, modified and appended-to binaries. On a macOS runner the inspector uses Apple's own.
- `piece/forge/` — the releasable piece: `piece.toml`, and notes under `release/`.
- `flake.nix` — `checks` for each system in `systems`, plus `packages.forge` and empty `legacyPackages.npRelease.forge.targets` so `np release` can publish the note. `nixpkgs` here serves the checks, the formatter and fenix; a project passes its own `pkgs`.
- `.github/workflows/` — `check.yml` for the harness; `release.yml` and `release-piece.yml` are the reusable release workflows a project calls at the forge tag it pins. This repository dispatches `release.yml` locally.

## Checks

`nix flake check` builds `fixture/` through the recipes on the runner's system: the CLI runs and its prefix holds `bin/tool`, its notices (no third-party package, the Rust standard library's) and its generated man page and completions at nixpkgs' paths, `declared`'s generation fails naming `man` and `complete-bash`, the CLI with declared files (on `x86_64-linux` and `aarch64-darwin`) holds a helper executable and a copied directory without symlinks, with each file's notices under its path; `fixture-notices/`'s notices build for all four targets with cfg-if's texts, pdqselect's supplied text, the crate's own licence and each target's toolchain files, fail without the table naming pdqselect, and refuse a missing or scalar table path at evaluation; the walker passes its prepared-metadata cases (found, missing, stale, contradicted, deduplicated, the crate's own licence); the release inspector (`lib.release.inspect`) passes the good prefixes and refuses each bad one with exactly its problems, and on `aarch64-darwin` passes `tool`'s own `darwin-aarch64` target and refuses copies of its binary that link a store library, carry an `LC_RPATH` into the store (both re-signed with nixpkgs' sigtool) or were changed after signing, and a bare unsigned Mach-O header (its `codesign -v` is `fixture-release/codesign.py`, so the check never reaches the host's `/usr/bin/codesign` and runs the same with or without Nix's sandbox); the libraries build, the four Rust checks pass with a dev shell that provides git, and the backend's bundle prints its greeting. The release targets (every target for `tool`, the manifest's for `declared`, an explicit `targets` argument over the manifest's, the refused `targets` and `generate` declarations, and the `files` that `rust.cli` refuses: a missing or unknown target key, a bad path, a path on, under or above `bin/tool`, `share/licenses/tool`, a generated file or another declared path, an entry without `notices` or `source`), the TypeScript lint checks, a web's backend URLs, the tools and (on `x86_64-linux`) the images are evaluated, not built. The prebuilt tools np pins are the exception: on `x86_64-linux` and `aarch64-darwin`, SurrealDB and the Supabase CLI are built from np's pins and run (`surreal version`, `supabase --version`).

CI is Ubuntu. After `nix flake check` it evaluates `checks.<system>.rust-release-targets` for every system the flake names, so the Linux table (`linux-x86_64`, `windows-x86_64`) and the Darwin table (`darwin-aarch64`, `darwin-x86_64`) both instantiate. Packing those archives is `np release` on a consumer: the job copies each target's prefix, runs `lib.release.inspect` from the consumer's locked forge on every file in it (README, Release), packs it whole, and does not run the packed binary. `x86_64-darwin` is not a system: nixpkgs unstable no longer instantiates it; the Intel Mac archive is `darwin-x86_64` on Apple Silicon.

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

To try it on a prefix by hand: `nix build --impure --expr 'let forge = builtins.getFlake (toString ./.); in forge.lib.release.inspect { pkgs = forge.inputs.nixpkgs.legacyPackages.${builtins.currentSystem}; }'` from this repository, then `result/bin/forge-release-inspect <target> <prefix> <piece> <kind>`.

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
