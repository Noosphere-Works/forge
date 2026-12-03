# forge

forge holds np's project recipes for Nix: how a project np emits builds its Rust crates, its TypeScript packages, its release binaries, its dev-shell tools and its deploy images. The `flake.nix` np emits calls `forge.lib` instead of carrying the recipes inline, so every project builds the same way and a fix lands in one place.

## Usage

```nix
# flake.nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    forge = {
      url = "github:noosphere-works/forge/v0.1.1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ flake-parts, forge, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "x86_64-linux"
        "aarch64-darwin"
      ];

      perSystem =
        {
          pkgs,
          self',
          system,
          ...
        }:
        let
          inherit (forge.lib) rust typescript;

          # The Cargo workspace: `Cargo.toml` at the root, crates in `crate/`.
          workspace = rust.workspace {
            inherit pkgs system;
            root = ./.;
          };
          cli = rust.cli {
            inherit workspace;
            crate = "cli";
          };
          agnostic = rust.library {
            inherit workspace;
            crate = "agnostic";
          };

          # The bun workspace: `bun.lock` at the root, packages in `package/`.
          bun = typescript.workspace {
            inherit pkgs;
            root = ./.;
          };
          site = typescript.web {
            workspace = bun;
            package = "site";
            backendUrls = typescript.backendUrls {
              inherit pkgs;
              backends = [
                {
                  key = "VITE_SITE_API_URL";
                  config = ./crate/api/deploy/fly.toml;
                }
              ];
            };
          };
          # `typescript-agnostic`: the Rust crate `agnostic` owns the plain name.
          typescriptAgnostic = typescript.library {
            workspace = bun;
            package = "agnostic";
          };
        in
        {
          packages = {
            default = workspace.defaultPackage;
            cli = cli.package;
            agnostic = agnostic.package;
            site = site.package;
            ${typescriptAgnostic.name} = typescriptAgnostic.package;
          };
          legacyPackages.npRelease.cli = cli.release;

          checks = rust.checks {
            inherit workspace;
            # The tests run with the dev shell's inputs, such as git and jj.
            devShell = self'.devShells.default;
            defaultPackage = self'.packages.default;
          };

          # The dev shell is the project's own; forge gives it the toolchains.
          devShells.default = pkgs.mkShell {
            packages = [
              workspace.toolchain
              bun.toolchain
              pkgs.git
              pkgs.jujutsu
            ];
          };

          formatter = pkgs.nixfmt;
        };
    };
}
```

Every recipe builds with the `pkgs` you pass, for the `system` you pass. forge brings its own crane, fenix and bunix, so a project declares none of them; forge's `flake.lock` pins them, and with them the Rust toolchain. A project can still override one, as `forge.inputs.fenix.follows = "fenix"`.

## Rust

`lib.rust.workspace { pkgs, system, root, crateDir ? "crate" }` is the Cargo workspace at `root`:

- `toolchain`: fenix's stable `cargo`, `clippy`, `rust-analyzer`, `rust-src` and `rustc`, with nightly `rustfmt`. Put it in the dev shell.
- `craneLib`: crane with `toolchain`.
- `src`: `root` cleaned, keeping crane's Cargo sources and everything under `<crateDir>/<crate>/src/` and `<crateDir>/<crate>/tests/` (the templates and fixtures a crate embeds or reads).
- `commonArgs`: `{ src; strictDeps = true; doCheck = false; }`. Packages build without running the tests; the `test` check runs them.
- `cargoArtifacts`: the workspace's dependencies, built with `doCheck = true` so the checks reuse them.
- `defaultPackage`: the whole workspace, `craneLib.buildPackage`.
- `windows`, `musl` and `appleX86`: `{ pkgs, toolchain, craneLib, commonArgs }` for `x86_64-pc-windows-gnu` (mingw, msvcrt), static `x86_64-unknown-linux-musl`, and `x86_64-apple-darwin` (same `pkgs` as the host, with that rust-std). The Windows and musl `pkgs` import the nixpkgs your `pkgs` comes from.
- `pkgs`, `system`, `root`, `crateDir`, `fenixPkgs`: what the pieces below read.

Each piece builds `--locked --package <crate>` from the whole workspace with `cargoArtifacts`, versioned from `<crateDir>/<crate>/Cargo.toml` at evaluation time (`0.0.0` when the crate inherits the workspace's version):

- `lib.rust.cli { workspace, crate, targets ? null, files ? { } }` returns `{ package, release.targets, release.notices }`. `targets` is the piece's set of archives. `release.targets` are those this build system offers: `linux-x86_64` (static musl) and `windows-x86_64` (mingw) on `x86_64-linux`, `darwin-aarch64` and `darwin-x86_64` (cross-compiled to `x86_64-apple-darwin`) on `aarch64-darwin` (the store's libiconv relinked to macOS's own and the binary re-signed, so it runs without Nix, as `lib.rust.portableDarwin` below), none elsewhere. A name this system does not build is left out. Without `targets`, the crate's own `Cargo.toml` selects them under `[package.metadata.np] targets = ["linux-x86_64", "darwin-aarch64"]`; with neither, every archive this system offers. An unknown name, an empty list or a value that is not a list of strings stops evaluation. Expose them under `legacyPackages`, which `nix flake check` neither builds nor recurses into.
- `package` and each `release.targets.<target>` are install prefixes: `bin/<crate>` (`bin/<crate>.exe` on Windows; every binary crane installs), the licence notices in `share/licenses/<crate>/` (below), the generated man page and completions (below), then the declared `files`. They are assembled with `runCommand`, so nothing is stripped, shebang-patched or re-signed after the build. The crane build itself is `passthru.binary` (a hand-built target that read `release.targets.<target>.cargoArtifacts` reads `.binary.cargoArtifacts`), `passthru.version` is the crate's version, and `passthru.generated` is the generated files alone (`null` without `generate`). `package` takes the build system's own target's files: `linux-x86_64` on `x86_64-linux`, `darwin-aarch64` on `aarch64-darwin`.
- `files` is keyed by target, then by path in the prefix:

  ```nix
  files = {
    darwin-aarch64 = {
      "libexec/tool/helper" = {
        source = "${inputs.toolbox.packages.aarch64-darwin.helper}/bin/helper";
        notices = [ "${inputs.toolbox.packages.aarch64-darwin.helper}/share/licenses/helper/LICENSE" ];
      };
    };
    darwin-x86_64 = { };
  };
  ```

  - `{ }` declares nothing for any target. Otherwise every target this system builds, and its own target for `package`, needs a key (`{ }` for nothing extra); a missing key or an unknown target name stops evaluation, and so does non-empty `files` for `package` on a system with no target of its own.
  - `source` is a path, a derivation or a string with context. A file is placed at the path; a directory's contents are copied under it. Copies dereference links and keep the executable bit, so the prefix holds no symlinks.
  - `notices` is required: the files whose text covers the file, or `[ ]` when it is under the CLI's own licence. An entry with another attribute stops evaluation.
  - A path is relative, with no empty, `.` or `..` component. `libexec/<crate>/` is the home for helper executables; `bin/<extra>` and `share/<crate>/` are allowed. forge owns `bin/<crate>`, `share/licenses/<crate>/` and the paths of the kinds the crate generates: a declared path on, under or above one of them or a generated file, or on, under or above another declared path of that target, stops evaluation naming both. A path that lands on another binary crane installed fails the build.
  - forge never rewrites or re-signs a declared file: the provider makes it portable (static musl on Linux; only system libraries, and signed, on macOS).
- A man page and shell completions, for a CLI that opts in by listing the kinds it answers in its `Cargo.toml`:

  ```toml
  [package.metadata.np]
  generate = ["man", "complete-bash", "complete-zsh", "complete-fish"]
  ```

  The CLI answers a hidden `--generate <kind>` by printing the text to stdout and exiting 0, before any start-up side effect (no HOME, network or log files); with clap, `clap_mangen::Man::new(Cli::command()).render(&mut stdout())` and `clap_complete::generate(shell, &mut Cli::command(), "<bin>", &mut stdout())`. forge runs `HOME=$TMPDIR <crate> --generate <kind>` once per build system, on the native build `package` ships, and every prefix of that system takes the same files, so no target binary runs. Each kind lands where nixpkgs' `installShellFiles` puts it:

  | Kind | Path |
  | --- | --- |
  | `man` | `share/man/man1/<crate>.1` |
  | `complete-bash` | `share/bash-completion/completions/<crate>.bash` |
  | `complete-zsh` | `share/zsh/site-functions/_<crate>` |
  | `complete-fish` | `share/fish/vendor_completions.d/<crate>.fish` |
  | `complete-powershell` | `share/powershell/<crate>.ps1` |
  | `complete-elvish` | `share/elvish/lib/<crate>.elv` |

  Without the key, nothing is generated. An empty list, an unknown or repeated kind, or a value that is not a list of strings stops evaluation. A kind whose run exits non-zero or prints nothing fails the build, naming every such kind. An argument the CLI gates with `#[cfg(target_os = …)]` shows in every target's files as the build system sees it.
- Licence notices: `share/licenses/<crate>/` holds the crate's own licence files, `THIRD-PARTY-NOTICES`, and `toolchain/`. `release.notices.<target>` is that directory for every selected target, on every system (it compiles nothing, so a project can build all of them before a release); `package` takes the build system's own triple's (`x86_64-unknown-linux-gnu`, `aarch64-apple-darwin`, …).
  - `THIRD-PARTY-NOTICES` lists every third-party package (one with a registry or git `source`) the crate reaches by normal and build edges in `cargo metadata --filter-platform <triple>` (`x86_64-unknown-linux-musl`, `x86_64-pc-windows-gnu`, `aarch64-apple-darwin`, `x86_64-apple-darwin`), with its name, version, `license` and repository, then the verbatim text of its `license-file` and of every file at any depth of its vendored source named `LICENSE*`, `LICENCE*`, `COPYING*`, `COPYRIGHT*`, `NOTICE*` or `UNLICENSE*` (any case). A text several packages ship byte for byte is printed once, under the list of those packages. Each declared file's notices follow under its path, or "Under <crate>'s own licence." for `notices = [ ]`. Workspace members and path dependencies fall under the project's own licence and are not listed. `cargo metadata` resolves features for the whole workspace, so the list may hold more than the binary links, never less; one exception: on a cross target, a build dependency whose `cfg` matches only the build host is left out, since its code runs at build time and is not shipped.
  - A package that ships no licence text fails the build, listing every such package as `name version (license)`. The remedy is a table in the workspace's root `Cargo.toml`, naming the crate and the files, relative to the workspace root, that hold its text as copied from upstream:

    ```toml
    [workspace.metadata.np.license-texts]
    oxc_allocator = ["license/oxc-LICENSE"]
    ```

    Every version of that crate that ships no text gets those files; a version that ships its own uses its own. A value that is not a non-empty list of relative paths to files stops evaluation, naming it. An entry that names no third-party package in `Cargo.lock` (stale), or whose every version now ships its own text (contradicted), fails the build.
  - The crate's own licence files are its `license-file`, otherwise `LICENSE*`, `LICENCE*` or `COPYING*` in its directory, otherwise the same names at the workspace root. A crate that declares `license` or `license-file` with no such file fails the build; one that declares neither ships none.
  - `toolchain/rust/COPYRIGHT-library.html` is the Rust standard library's, from the toolchain's `rustc`. The musl target adds `toolchain/musl/COPYRIGHT` from the musl source nixpkgs builds; the Windows target adds `toolchain/mingw-w64/COPYING.MinGW-w64-runtime.txt` (the mingw-w64 runtime and import libraries) and `toolchain/mingw-w64/winpthreads-COPYING` (winpthreads, whose `libpthread.a` crane links) from the mingw-w64 source. libgcc and LLVM's libunwind, also linked statically, carry runtime exceptions that ask for no notice. A missing toolchain file fails the build.
- `lib.rust.notices { craneLib, src, crate, triple, licenseTexts ? { } }` builds that directory for `crate` in the Cargo workspace `src` (which must keep the licence files: crane's source filter drops them), so a flake that builds another Cargo project for a declared file can give its notices the same way. `licenseTexts` maps a crate name to a list of files. `craneLib` is the build system's, whatever `triple` is; its `rustc` must ship `share/doc/rust/COPYRIGHT-library.html`, as fenix's does.
- `lib.rust.portableDarwin { pkgs, binaries }` returns `{ nativeBuildInputs, postFixup }` to merge into a Darwin derivation's arguments (replacing its own of those two): each of `binaries`, paths relative to `$out` such as `[ "bin/helper" ]`, has the store's libiconv relinked to `/usr/lib/libiconv.2.dylib`, the build fails if one still links a `/nix/store` library, and `autoSignDarwinBinariesHook` re-signs it. `rust.cli` builds its Darwin targets with it.
- `lib.rust.backend { workspace, crate }` returns `{ package }`.
- `lib.rust.library { workspace, crate }` returns `{ package }`, which installs nothing.

`lib.rust.checks { workspace, devShell, defaultPackage ? workspace.defaultPackage }` returns `{ build, clippy, fmt, test }`: `build` is `defaultPackage`, `clippy` runs `--all-targets --all-features -- --deny warnings`, `fmt` runs `cargo fmt --check`, and `test` runs the tests with `devShell.nativeBuildInputs`.

## TypeScript

`lib.typescript.workspace { pkgs, root, exclude ? [ ".types" ], packageDir ? "package" }` is [bunix](https://github.com/noosphere-works/bunix)'s `lib.workspace { pkgs, root, exclude }` (`nodeModules`, `members`, `src`, `mkDerivation`, `bunArgs`, `copyNodeModules`) plus:

- `toolchain`: `bun`, `nodejs` (for the `#!/usr/bin/env node` shims) and `typescript-language-server`. Put it in the dev shell.
- `pkgs`, `root`, `packageDir`: what the pieces below read. A package's directory is `<packageDir>/<package>`, and it must be a workspace member.

Each piece builds in its own copy of the workspace with the `node_modules` tree `bun.lock` names copied in, versioned from its `package.json` at evaluation time (`0.0.0` when it declares none):

- `lib.typescript.web { workspace, package, backendUrls ? { } }` returns `{ package }`: the Vite production build (Vite's own `node_modules/vite/bin/vite.js`, as Vike expects), `dist` as `$out` without `client/.vite` and `assets.json`. Each `backendUrls` attribute is set in the build's environment.
- `lib.typescript.backend { workspace, package }` returns `{ package }`: `bun build <dir>/src/index.ts --target=bun`, the bundle in `$out`.
- `lib.typescript.library { workspace, package, root ? workspace.root, crateDir ? "crate" }` returns `{ name, package }`: a `tsc --build` type check that installs nothing. `name` is `typescript-<package>` where `<root>/<crateDir>/<package>/Cargo.toml` exists, so the Rust crate keeps the plain name, and `<package>` otherwise.
- `lib.typescript.backendUrls { pkgs, backends }`, with `backends` a list of `{ key; config; }`, returns `{ <key> = "https://<app>.fly.dev"; }` for each backend whose `config` (its committed `deploy/fly.toml`) names an `app`. A backend without one is left out.
- `lib.typescript.checks { pkgs, root }` returns `{ typescript-build, typescript-check }`: oxlint with type checking, and oxfmt. They run `bun install --frozen-lockfile`, so they need the network.

## Tools

`lib.postgres { pkgs }` is PostgreSQL 17 with pgTAP and plpgsql_check.

`lib.tools.fetched { pkgs, pname, version, sources, install, stdenv ? pkgs.stdenv, ... }` fetches the artefact `sources` names for the host system and runs `install` as its `installPhase`. `sources` is `{ "<system>" = { url; sha256; }; }`; a host without an entry stops evaluation with `Unsupported system for <pname>: <system>`. Every other attribute goes to the derivation.

On top of it, each with `{ pkgs, version, sources }`:

- `lib.tools.surrealdb`: `bin/surreal`.
- `lib.tools.surrealkit`: `bin/surrealkit`.
- `lib.tools.supabase`: `bin/supabase` and `bin/supabase-go`.

```nix
surrealdb = forge.lib.tools.surrealdb {
  inherit pkgs;
  version = "4.0.1";
  sources = {
    aarch64-darwin = {
      url = "https://github.com/surrealdb/surrealdb/releases/download/v4.0.1/surreal-v4.0.1.darwin-arm64.tgz";
      sha256 = "sha256-gu+dqVjMzL8Tp9hXQgjb7sLr9PhzKlECRsjXPvbjlH0=";
    };
    x86_64-linux = {
      url = "https://github.com/surrealdb/surrealdb/releases/download/v4.0.1/surreal-v4.0.1.linux-amd64.tgz";
      sha256 = "sha256-nZ0mMTvz8a7/0Gbe+Uk5MseQU/ybyo8bOfg9UR9lV30=";
    };
  };
};
```

## Image

`lib.image { flake, piece, kind, port, site ? null }` is the OCI image Fly runs for a piece, built for `x86_64-linux` with `dockerTools.streamLayeredImage`:

- `flake`: the project's flake. `image` reads only `flake.inputs.nixpkgs` and `flake.packages.x86_64-linux.<name>`, so any attribute set of that shape will do.
- `piece`: the package to run.
- `kind`: `rust-backend` (runs `bin/<piece>`), `typescript-backend` (runs `index.js` with bun) or `web` (static-web-server on the package's `client`).
- `port`: the port, set as `<PIECE>_PORT`.
- `site`: for a backend, the web package it serves from its own origin, set as `<PIECE>_SITE_ROOT`. `null` or `""` for none.

## Release

`np release` dispatches the project's `.github/workflows/release.yml`. np emits that file as a stub that calls this repository at the same tag as the `forge` input:

```yaml
jobs:
  release:
    uses: noosphere-works/forge/.github/workflows/release.yml@v0.1.1
    with:
      target_sha: ${{ inputs.target_sha }}
      releases: ${{ inputs.releases }}
    permissions:
      contents: write
    secrets: inherit
```

`secrets: inherit` hands forge one optional secret, `NP_GIT_TOKEN`. Set it when the flake depends on a private github.com repository, such as a cargo git dependency in `Cargo.lock` (crane fetches it with `builtins.fetchGit` while Nix evaluates the flake) or a private `github:` or `git+https` flake input. Make it a fine-grained, read-only token: the repository access lists those private repositories, and its only permission is Contents: read. Store it as an Actions secret on the project's repository, or as an organization secret the repository can read.

forge passes it to the jobs that run Nix on the project, and to no other: `plan` (`nix eval`), and the piece's `build` and `binary` (`nix build`). Each of those steps sets it, for that step only, as git's `url.https://x-access-token:<token>@github.com/.insteadOf https://github.com/` (through `GIT_CONFIG_COUNT`, which Nix's git fetcher honours) and as Nix's `access-tokens = github.com=<token>` (through `NIX_CONFIG`, for `github:` inputs; it takes the place of the run's own token there). Nix evaluates, and so fetches, in the job's own process, not in the daemon, so the step's environment carries it to both `nix eval` and `nix build`. `publish` never receives it. Without it, the jobs run exactly as before.

For each release target the flake lists under `legacyPackages.<system>.npRelease.<piece>.targets`, the `binary` job builds that target's install prefix, inspects it, and packs the whole prefix as `<piece>-<target>.tar.gz`. The archive has no top-level directory: its members are `./bin/<piece>` (`./bin/<piece>.exe` on Windows), `./share/licenses/<piece>/…` and whatever else the prefix holds, so `tar -xzf <piece>-<target>.tar.gz -C ~/.local` installs it. The prefix is packed from a copy whose files and directories its owner can write, so extracting it never leaves a read-only directory behind. Archives packed by forge 0.1.16 and earlier held `$out/bin` at their root (`./<piece>`); a consumer that extracts `./<piece>` must now extract `./bin/<piece>`. This applies to every kind with targets, flake pieces and hand-listed targets included.

The inspector is `lib.release.inspect { pkgs }`, a program run as `forge-release-inspect <target> <prefix> <piece> <kind>`. The job builds it from the forge the project's flake locks (`flake.inputs.forge`, with the flake's `nixpkgs`), so its rules move with that input; a lock from before it existed fails the job with "the flake's forge has no `lib.release.inspect`: update the forge input", and nothing is packed. It judges every file in the prefix by `file`'s reading, and refuses the target, listing each problem by its path:

- The prefix holds `bin/<piece>` (`bin/<piece>.exe` on Windows), and regular files and directories only: no symlinks. A CLI's (`kind` `cli`) also holds a non-empty `share/licenses/<piece>/THIRD-PARTY-NOTICES`.
- An ELF file belongs to `linux-x86_64` only: x86-64, no program interpreter (static), no `/nix/store` in its program headers or dynamic section.
- A Mach-O file belongs to the Darwin targets only: it holds the target's architecture (`lipo -archs`), links no `/nix/store` library (`otool -L`), has no `LC_RPATH` into `/nix/store` (`otool -l`), and passes `codesign -v`. `codesign` comes from `PATH` (the runner's `/usr/bin/codesign`); `otool` and `lipo` ship with the inspector on Darwin only, so a Mach-O file is inspected on macOS alone.
- A PE file belongs to `windows-x86_64` only: PE32+ x86-64, importing (`objdump -p`) no mingw runtime DLL (`libwinpthread-1.dll`, `libgcc_s_seh-1.dll`, `libstdc++-6.dll`, …) unless that DLL ships in the same directory, where Windows finds it.
- Any other file has no `#!` line naming `/nix/store`; one that is not executable has no `/nix/store` in its text. An executable is not searched beyond its `#!` line, since a Rust binary embeds the paths of its vendored sources.

forge never rewrites or re-signs a file it did not build: a declared file that fails is the provider's to make portable.

To change a recipe, see [CONTRIBUTING.md](CONTRIBUTING.md).

## Caches and runners

The Rust toolchain comes prebuilt from [nix-community.cachix.org](https://nix-community.cachix.org): fenix keeps its own nixpkgs, so its paths are the ones that cache serves, and the release and image jobs trust it. Release builds use only `cargo`, `clippy`, `rustc` and `rust-std`; the dev shell's toolchain adds rust-analyzer, rust-src and nightly rustfmt.

The dependency build sees every workspace member at version 0.0.0, so a release's version bump does not change it: only a dependency change rebuilds the dependencies. A path dependency on a workspace member must therefore carry no `version` requirement.

A project can also give the release and image jobs its own binary cache and runners. Everything is optional, read from the caller's GitHub settings, and paid for by the caller: forge names no cache and no runner of its own.

| Setting | Kind | Holds |
| --- | --- | --- |
| `NP_NIX_CACHE` | variable | An S3-compatible cache, e.g. `s3://<bucket>?endpoint=<account>.r2.cloudflarestorage.com&region=auto` for Cloudflare R2 |
| `NP_NIX_CACHE_PUBLIC_KEY` | variable | The cache's public key, `<name>:<base64>` (from `nix key convert-secret-to-public`) |
| `NP_NIX_CACHE_ACCESS_KEY_ID`, `NP_NIX_CACHE_SECRET_ACCESS_KEY` | secrets | A token that may read and write that bucket only |
| `NP_NIX_CACHE_SIGNING_KEY` | secret | The secret key every uploaded path is signed with (`nix key generate-secret --key-name <name>`) |
| `NP_LINUX_RUNNER`, `NP_MACOS_RUNNER` | variables | Runner labels, e.g. `blacksmith-8vcpu-ubuntu-2404`; empty means `ubuntu-latest` and `macos-15` |
| `NP_FREE_RUNNER_DISK` | variable | `true` to delete the Linux runner's preinstalled toolchains first, for a large build on GitHub's runner (about 14 GB free); otherwise skipped |

np's emitted `release.yml` passes the variables to `release.yml` (`nix_cache`, `nix_cache_public_key`, `linux_runner`, `macos_runner`, `free_runner_disk`) with `secrets: inherit`, and its `image.yml` reads them itself. With the cache set, the jobs read it; with the two token secrets too, the Nix daemon reads it with that token; with the signing key as well, a post-build hook signs and uploads every path a job builds, the compiled dependencies included, compressed with zstd. Set the variables and secrets at the organisation to share one cache across its repositories; Nix never deletes from the bucket, so give it an expiry rule.

## License

MIT, see [LICENSE.md](LICENSE.md).
