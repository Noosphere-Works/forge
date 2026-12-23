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
        { pkgs, system, ... }:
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

- `toolchain`: fenix's stable `cargo`, `clippy`, `rust-analyzer`, `rust-src` and `rustc`, with nightly `rustfmt`, and the `wasm32-unknown-unknown` std when the workspace has a Bevy app or a gpui app that declares a web build (below), for that web build. Put it in the dev shell.
- `craneLib`: crane with fenix's stable `cargo`, `rustc` and `rust-std`, what a build needs.
- `src`: `root` cleaned, keeping crane's Cargo sources and everything under `<crateDir>/<crate>/src/` and `<crateDir>/<crate>/tests/` (the templates and fixtures a crate embeds or reads).
- `commonArgs`: `{ src; strictDeps = true; doCheck = false; }`. Packages build without running the tests; `np check` runs them.
- `cargoArtifacts`: the workspace's dependencies, built once for every piece.
- `defaultPackage`: the whole workspace, `craneLib.buildPackage`.
- `window`: the desktop apps and what their windows need, by engine. A desktop app's engine is `engine` in its `[package.metadata.np.desktop]` table: `"bevy"` for a Bevy app, and gpui for anything else or no `engine` at all, as np reads it.
  - `members`: the package names of the members the root `Cargo.toml` lists under `[workspace] members` whose manifest has `[package.metadata.np.desktop]` (the key's presence decides, as it does for np). When there are any, `cargoArtifacts` and `defaultPackage` build `--locked --workspace` with an `--exclude <member>` for each, so no other piece compiles a window toolkit, and a root `default-members` no longer narrows them. Without any, they build the root's default members, as before. A member that depends on a desktop app still pulls it into those builds.
  - The window sets, per engine and system. On `aarch64-darwin` both are empty: nixpkgs' default SDK and linker build either toolkit's window. On `x86_64-linux`:

    | | gpui | Bevy |
    | --- | --- | --- |
    | `nativeBuildInputs` | `pkg-config` | `pkg-config` |
    | `buildInputs` | `libxkbcommon libxcb fontconfig` | `alsa-lib udev wayland libxkbcommon` |
    | Run path (the libraries the window opens by name) | `wayland vulkan-loader libglvnd` | `vulkan-loader libx11 libxcursor libxi libxrandr libxkbcommon wayland alsa-lib-with-plugins` |

    Bevy's lists are Bevy's own Nix instructions. A Bevy app on Linux is unproven: nothing has yet built or started one from this set, so a missing library there is possible. With either engine the window's `VK_DRIVER_FILES` (in `runEnvironment`, below) names nixpkgs' Mesa Vulkan drivers but PowerVR's, from a directory of their manifests, then the host's in `/run/opengl-driver/share/vulkan/icd.d` (NixOS's, such as NVIDIA's; absent elsewhere), so a window draws on the host's GPU, and on Mesa's lavapipe, on the CPU, where there is none. PowerVR's driver is left out because on a machine without its device it fails device enumeration and the loader logs an error; NixOS's own Mesa in `/run/opengl-driver` still carries it. The tests' `VK_DRIVER_FILES` (in `testEnvironment`) names one manifest, Mesa's lavapipe (`share/vulkan/icd.d/lvp_icd.<cpu>.json`, as nixpkgs' `mesa.llvmpipeHook` names it), so a test that draws runs the same driver on every host, GPU or not, and the loader tries no other.
  - `devInputs`: a `mkShell` that only carries inputs, for the dev shell's `inputsFrom`; never entered or built. It carries the engines present: Bevy's set when there is a Bevy app, gpui's when there is another desktop app or no Bevy app at all; with both, each list is the union, each entry once. So a workspace without a Bevy app carries gpui's set, and a Bevy-only one no gpui library. On `x86_64-linux` it also carries a setup hook that appends `-C link-arg=-Wl,-rpath,<run path>` to `CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS`, so every binary cargo links in the dev shell for the host (the app, a `bevy/dynamic_linking` dylib, tests) finds the window's libraries through its own DT_RUNPATH, as nixpkgs links programs that `dlopen` them. Nothing goes on `LD_LIBRARY_PATH`, which every child would inherit: a host program a window process or a test starts (xauth, xdotool, aplay, xdpyinfo) keeps the host's libraries, where the store's, built against Nix's glibc, would fail it. Cargo's rules apply: a `RUSTFLAGS` or `CARGO_ENCODED_RUSTFLAGS` in the environment replaces these flags, and these replace `build.rustflags` from a `.cargo/config.toml`, while `target.<triple>.rustflags` there are added to them.
  - `runEnvironment`: what a window process people run needs to start (np's `np up`, a `cargo run`), for those processes alone, never the shell: `{ }` on `aarch64-darwin`; on `x86_64-linux` `VK_DRIVER_FILES`, the host's GPU drivers and Mesa's, above.
  - `testEnvironment`: what tests that draw need, for the test runs alone, never the shell: `{ }` on `aarch64-darwin`, where tests draw on Metal; on `x86_64-linux` `VK_DRIVER_FILES`, Mesa's lavapipe alone. Unlike the run path, each value is an environment variable, so it also reaches the programs a window process or a test starts: the Vulkan loader takes its driver list only from the environment or from paths every Vulkan program reads, and a host Vulkan program started there would load the store's drivers against the host's glibc.
  - `engines.gpui` and `engines.bevy`: each engine's own `{ nativeBuildInputs, buildInputs, runEnvironment, testEnvironment, runPath }`, whatever the workspace holds; `runPath` is the library path of the libraries its window opens by name (`""` on `aarch64-darwin`). `rust.gpui` builds with `engines.gpui`, and `rust.bevy` its macOS app with `engines.bevy`.
  - On any other system, `devInputs`, `runEnvironment`, `testEnvironment` and `engines` stop evaluation; `members` is still read.
- `wasmBindgen`: the `wasm-bindgen` CLI a web build runs (a Bevy app's, or a gpui app's), for the dev shell's packages. It is the version the root's `Cargo.lock` locks for the `wasm-bindgen` crate, as `wasm-bindgen-cli_<major>_<minor>_<patch>` from the nixpkgs your `pkgs` comes from, since the CLI must equal the crate exactly. When that cannot be had, it is a stand-in named `wasm-bindgen` that prints why to stderr and exits 1, so the dev shell still evaluates and only the web build fails: nixpkgs does not package the locked version (the message names it, nixpkgs' newest `wasm-bindgen-cli`, and the fix: `np nix flake update nixpkgs`, or a lock at a packaged version); `Cargo.lock` does not exist yet; it locks no `wasm-bindgen`; or it locks several versions, which the message lists. The stand-in carries the same message as `passthru.refusal`, which `rust.bevy` gives as `release.refusal`; a packaged CLI has no `refusal`. It is evaluated only where the dev shell or a web build names it.
- `wasm`: `{ toolchain, craneLib }` for a web build, a Bevy app's or a gpui app's: the build toolchain with the `wasm32-unknown-unknown` std, with the same `pkgs`.
- `windows`, `musl` and `appleX86`: `{ pkgs, toolchain, craneLib, commonArgs }` for `x86_64-pc-windows-gnu` (mingw, msvcrt), static `x86_64-unknown-linux-musl`, and `x86_64-apple-darwin` (same `pkgs` as the host, with that rust-std). The Windows and musl `pkgs` import the nixpkgs your `pkgs` comes from.
- `pkgs`, `system`, `root`, `crateDir`, `fenixPkgs`: what the pieces below read.

Each piece builds `--locked --package <crate>` from the whole workspace with `cargoArtifacts`, versioned from `<crateDir>/<crate>/Cargo.toml` at evaluation time (`0.0.0` when the crate inherits the workspace's version):

np is the one validator of what a crate's manifest declares under `[package.metadata.np]`: `np doctor` reports each declaration np refuses, and `np release` refuses it before anything builds. np also binds each crate to the recipe for its kind. A recipe reads only the keys it needs, and stops evaluation, naming the key and pointing at `np doctor`, when a value it needs is missing or one it cannot build with.

- `lib.rust.cli { workspace, crate, targets ? null, files ? { } }` returns `{ package, release.targets }`. `targets` is the piece's set of archives. `release.targets` are those this build system offers: `linux-x86_64` (static musl) and `windows-x86_64` (mingw) on `x86_64-linux`, `darwin-aarch64` and `darwin-x86_64` (cross-compiled to `x86_64-apple-darwin`) on `aarch64-darwin` (the store's libiconv relinked to macOS's own and the binary re-signed, so it runs without Nix, as `lib.rust.portableDarwin` below), none elsewhere. A name this system does not build is left out. Without `targets`, the crate's own `Cargo.toml` selects them under `[package.metadata.np] targets = ["linux-x86_64", "darwin-aarch64"]`; with neither, every archive this system offers. An unknown name, an empty list or a value that is not a list of strings stops evaluation. A crate whose manifest has `[package.metadata.np.desktop]` is a desktop app, and `rust.cli` stops evaluation naming it. Expose them under `legacyPackages`, which `nix flake check` neither builds nor recurses into.
- `package` and each `release.targets.<target>` are install prefixes: `bin/<crate>` (`bin/<crate>.exe` on Windows; every binary crane installs), the generated man page and completions (below), then the declared `files`. They are assembled with `runCommand`, so nothing is stripped, shebang-patched or re-signed after the build. The crane build itself is `passthru.binary` (a hand-built target that read `release.targets.<target>.cargoArtifacts` reads `.binary.cargoArtifacts`), `passthru.version` is the crate's version, and `passthru.generated` is the generated files alone (`null` without `generate`). `package` takes the build system's own target's files: `linux-x86_64` on `x86_64-linux`, `darwin-aarch64` on `aarch64-darwin`.
- `files` is keyed by target, then by path in the prefix:

  ```nix
  files = {
    darwin-aarch64 = {
      "libexec/tool/helper" = "${inputs.toolbox.packages.aarch64-darwin.helper}/bin/helper";
    };
    darwin-x86_64 = { };
  };
  ```

  - `{ }` declares nothing for any target. Otherwise every target this system builds, and its own target for `package`, needs a key (`{ }` for nothing extra); a missing key or an unknown target name stops evaluation, and so does non-empty `files` for `package` on a system with no target of its own.
  - Each entry is its source: a path, a derivation or a string with context. A file is placed at the path; a directory's contents are copied under it. Copies dereference links and keep the executable bit, so the prefix holds no symlinks. Any other value stops evaluation.
  - A path is relative, with no empty, `.` or `..` component. `libexec/<crate>/` is the home for helper executables; `bin/<extra>` and `share/<crate>/` are allowed. forge owns `bin/<crate>` and the paths of the kinds the crate generates: a declared path on, under or above one of them or a generated file, or on, under or above another declared path of that target, stops evaluation naming both. A path that lands on another binary crane installed fails the build.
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

  Without the key, nothing is generated. A value that is not a list of kinds forge generates stops evaluation, naming the key; `np doctor` says what is wrong with it. A kind whose run exits non-zero or prints nothing fails the build, naming every such kind. An argument the CLI gates with `#[cfg(target_os = …)]` shows in every target's files as the build system sees it.
- `lib.rust.gpui { workspace, crate, targets ? null, files ? { } }` returns `{ package, release.targets }`, and `web` when the app declares one (below), for a gpui desktop app: a crate whose manifest has `[package.metadata.np.desktop]`. np binds this recipe to a gpui app and `rust.bevy` to a Bevy app (`engine = "bevy"`).
  - The manifest:

    ```toml
    [package.metadata.np.desktop]
    title = "Demo"                 # the app's name: 1 to 15 characters, none of / \ : * ? " < > |, no control character
    identifier = "org.example.demo"  # the macOS bundle identifier: letters, digits and - in two or more parts joined by .
    ```

    `title` is read everywhere, and `identifier` where the bundle is built (on `aarch64-darwin` when the piece targets `darwin-aarch64`); a value missing or one forge cannot build with stops evaluation, naming the key. `icon.png` beside the `Cargo.toml` is the app's icon, read from `root`, so a new icon rebuilds only what holds it.
  - The build is `--locked --package <crate>` on dependencies of its own (`cargoArtifacts` leaves desktop apps out), with `window.engines.gpui`'s inputs, never the dev shell's union, so a Bevy app beside it changes nothing in its build. On `aarch64-darwin` it is made portable as `lib.rust.portableDarwin` below, its `nativeBuildInputs` joined with the window's. On `x86_64-linux` it is linked in Nix, with `window.engines.gpui.runPath` added to its run path for the libraries the window opens by name.
  - `targets` and `[package.metadata.np] targets` select among `darwin-aarch64` and `linux-x86_64`, as for a CLI. Each is built on its own system alone, so `release.targets` holds this system's one target when the piece releases it, and nothing on another system.
  - `release.targets.darwin-aarch64` is `$out/<title>.app`, with `passthru.bundle = "<title>.app"` and the build as `passthru.binary`:

    ```
    <title>.app/Contents/Info.plist              CFBundleExecutable, CFBundleIdentifier, CFBundleName, CFBundleDisplayName,
                                                 CFBundleShortVersionString and CFBundleVersion (the crate's version),
                                                 CFBundlePackageType APPL, CFBundleIconFile AppIcon, CFBundleInfoDictionaryVersion 6.0,
                                                 LSMinimumSystemVersion (nixpkgs' darwinMinVersion), NSHighResolutionCapable
    <title>.app/Contents/MacOS/<crate>           the app, the only file there
    <title>.app/Contents/Resources/AppIcon.icns  from icon.png
    <title>.app/Contents/Helpers/<tool>          declared helper tools, flat
    <title>.app/Contents/Frameworks/…            declared libraries and frameworks
    <title>.app/Contents/Resources/…             declared resources
    ```

    It is not sealed: a release seals it ad hoc with the runner's `codesign`. codesign does not police where code lies, so the bundle step reads every file's type and fails, naming each path, on Mach-O code anywhere but `MacOS/<crate>`, `Helpers/` and `Frameworks/`, on a file in `Helpers/` that is not Mach-O, and on a folder in `Helpers/`. The bundle holds no symlinks.
  - `release.targets.linux-x86_64` is the install prefix without its binary: `share/applications/<crate>.desktop` (`Name=<title>`, `Exec`, `Icon` and `StartupWMClass` the crate's name, which is the window's `app_id`), `share/icons/hicolor/512x512/apps/<crate>.png`, and the declared files. The release binary is built outside Nix, with the flake's toolchain and the runner's C toolchain and libraries, on a runner whose glibc is the floor; the job reads `passthru.native`: `crate`, `triple`, `toolchain` (the build toolchain, without `rust-src`, so std's panic locations stay `/rustc/<commit>/…` rather than naming the store), `vendor` (the vendored crates), `rustflags` (`-C linker-features=-lld`, the runner's linker rather than the toolchain's wrapped `ld.lld`, which adds a run path; and `--remap-path-prefix=<vendor>=/cargo/vendor`, so the vendored crates' panic locations do not name the store), `glibc` (`2.39`, Ubuntu 24.04's, the floor: the oldest glibc the binary runs on), `packages` and `runtime` (the apt packages the build and a run need) and `needed` (the shared libraries the binary may name), `cargoArgs` (`[ "--release" ]`, cargo's arguments after `--package <crate>`) and `profile` (`release`, the folder under `target/<triple>/` that holds the binary). It places the binary at `bin/<crate>` (Release, below).
  - `package` is the app on this system when the piece targets this system: on `aarch64-darwin`, `Applications/<title>.app` (the release target's bundle) with `bin/<crate>` linking to its executable; on `x86_64-linux`, the prefix with the Nix build at `bin/<crate>`. Otherwise, on any system, it is an empty output.
  - `files` is keyed and checked as for a CLI, over the two targets. A `darwin-aarch64` path is relative to the bundle's `Contents/` and must be `Helpers/<name>` or lie under `Frameworks/` or `Resources/`; forge owns `Info.plist`, `MacOS`, `Resources/AppIcon.icns` and `_CodeSignature`. On `linux-x86_64`, forge owns `bin/<crate>`, the entry and the icon.
  - Each system builds only its own target, but `checkFiles` evaluates every target's entries on every system. So an entry names its source for the target's own system, never for the system evaluating it, and must evaluate on either. To ship another piece's release as a helper, take that piece's per-target release from the flake's own outputs, `inputs.self.legacyPackages.${system}.npRelease.<piece>.targets.${target}`, with `system` the target's system. A per-system binding such as `self'` names the evaluating system, where the other target does not exist, so evaluation stops there. A desktop app `noema` that ships its project's CLI `noet` and a tool from another flake:

    ```nix
    noema-files =
      let
        noet =
          system: target: "${inputs.self.legacyPackages.${system}.npRelease.noet.targets.${target}}/bin/noet";
        tool = system: name: "${inputs.station.packages.${system}.${name}}/bin/${name}";
      in
      {
        darwin-aarch64 = {
          "Helpers/noet" = noet "aarch64-darwin" "darwin-aarch64";
          "Helpers/rg" = tool "aarch64-darwin" "rg";
        };
        linux-x86_64 = {
          "libexec/noet/noet" = noet "x86_64-linux" "linux-x86_64";
          "libexec/noet/rg" = tool "x86_64-linux" "rg";
        };
      };
    noema-piece = inputs.forge.lib.rust.gpui { workspace = rust; crate = "noema"; files = noema-files; };
    ```

    The other system's entries are evaluated, not built: each system's release job builds only its own target.
  - `web` is the app's web build, on every system, when its manifest declares one, with the most bytes the wasm module may weigh compressed with brotli at quality 11 (np reads the same key):

    ```toml
    [package.metadata.np.web]
    limit = 5000000
    ```

    `package` carries the web build as its `web` attribute too, so `lib.image`'s `gpui-web` kind finds it in the flake's package.
    Without the key there is no `web`, and nothing else changes. A `limit` missing or not a positive integer stops evaluation of `package`, `release.targets` and `web`, naming the key. The crate's library is built for `wasm32-unknown-unknown` with `workspace.wasm`: `cargo rustc --release --locked --package <crate> --lib --crate-type cdylib -- -C link-arg=-zstack-size=8388608` (an 8 MiB stack), with the release profile set by environment to `opt-level = "z"`, `lto = true`, `codegen-units = 1`, `panic = "abort"`, no debug information and `strip = true`, on dependencies of its own built the same way, with `--remap-path-prefix=<vendor>=/cargo/vendor`. Stable Rust builds gpui-kit for the web when its `web-threads` feature is left out (`default-features = false`). It is bound by `workspace.wasmBindgen` (`--target web --no-typescript`); there is no `wasm-opt`, which left a gpui module larger after brotli. The build prints the module's size raw, with gzip (level 9) and with brotli (quality 11), writes them with the limit to `$out/size.json`, and fails when the brotli size exceeds `limit`.

    `$out/client/` is the site: `web/`'s files (the crate's `web/index.html` is required, and read from `root` as the icon is), `<crate>.js`, `<crate>_bg.wasm` and any `snippets/` the glue imports, gpui-kit's icons under `assets/icons/` (the `gpui-kit-assets` crate `Cargo.lock` locks, whose web build fetches each icon from there; none when the lock holds no such crate), and brotli (`.br`) and gzip (`.gz`) copies of the glue and the module. `web/` may not hold a path the build writes (`<crate>.js`, `<crate>_bg.wasm`, `snippets`, `assets/icons`).
- `lib.rust.bevy { workspace, crate }` returns `{ package, release }` for a Bevy app: a desktop app whose `[package.metadata.np.desktop]` sets `engine = "bevy"`.
  - The manifest is a gpui app's, with every target always released:

    ```toml
    [package.metadata.np.desktop]
    engine = "bevy"
    title = "Leave Earth"                     # the desktop rule: 1 to 15 characters, none of / \ : * ? " < > |, no control character
    identifier = "dev.noosphere.leave-earth"  # required: every release builds the macOS bundle
    ```

    `title` and `identifier` (every release builds the bundle) are read as for a gpui app, a value missing or one forge cannot build with stopping evaluation, naming the key; so does a crate folder without `icon.png` (the app's icon) or `web/index.html` (the page). The recipe takes no `targets` or `files`.
  - The crate's `icon.png`, `web/` and `assets/` are read from `root`, as a gpui app's icon is, so new assets or a new page rebuild only what holds them. `assets/` is optional; every archive below carries it whole when it is there.
  - Every build is the release configuration: `--locked --package <crate> --bin <crate> --no-default-features` (the window binary, without the dev features a Bevy crate's defaults turn on), on dependencies of its own built the same way, with `--remap-path-prefix=<vendor>=/cargo/vendor`, so no panic location of a vendored crate names the store. The workspace's root `Cargo.toml` declares the profiles: `bevy-release` for the natives, `bevy-web-release` for the web.
  - `package` is the web build, on every system: `$out/client/` holding the site below with brotli (`.br`, quality 11) and gzip (`.gz`, level 9) copies of `<crate>.js` and `<crate>_bg.wasm`, which `lib.image`'s `bevy-web` kind serves. The wasm is built with `workspace.wasm` for `wasm32-unknown-unknown` in `bevy-web-release`, bound by `workspace.wasmBindgen` (`--target web --no-typescript`) and shrunk with binaryen's `wasm-opt -Os` from your `pkgs`. A stand-in `wasmBindgen` fails that build with its message.
  - `release.refusal` is `workspace.wasmBindgen.refusal`, the stand-in's message, or `null` when the locked CLI is packaged: a release refuses the piece with it before any build.
  - `release.targets` are the targets the build system offers, each with `passthru.version`:

    | Target | Built on | The archive holds | Assets at |
    | --- | --- | --- | --- |
    | `darwin-aarch64` | `aarch64-darwin` | `<title>.app`: `rust.gpui`'s bundle (`Info.plist`, `MacOS/<crate>`, `Resources/AppIcon.icns`), `passthru.bundle` and `passthru.binary` as there, and `passthru.failures` (below) for its start | `<title>.app/Contents/Resources/assets/` |
    | `linux-x86_64` | `x86_64-linux` | `rust.gpui`'s prefix (`bin/<crate>`, the launcher entry, the icon) | `share/<crate>/assets/` |
    | `windows-x86_64` | `x86_64-linux` | `bin/<crate>.exe` | `share/<crate>/assets/` |
    | `web` | `x86_64-linux` | the site: `web/`'s files, `<crate>.js`, `<crate>_bg.wasm` and any `snippets/` the glue imports | `assets/` |

    The macOS app is built in Nix with `window.engines.bevy`'s inputs (none on macOS) and made portable as `lib.rust.portableDarwin` does, so it needs macOS 14 (nixpkgs' `darwinMinVersion`) or newer. `web/` may not hold a path the web build writes (`<crate>.js`, `<crate>_bg.wasm`, `snippets`, `assets`).
  - The two native prefixes on `x86_64-linux` hold no binary: the release job builds it outside Nix and places it, reading `passthru.native`. Both carry `crate`, `cargoArgs` (`[ "--profile" "bevy-release" "--bin" <crate> "--no-default-features" ]`, after `--package <crate>`), `profile` (`bevy-release`, the folder under `target/<triple>/`), `toolchain` (the build toolchain), `runtime` and `needed`, and `failures`: fixed strings, any of which in a line of the app's output fails its start (`panicked at`, and ` ERROR `, a line Bevy logs at that level with colour off, as a missing asset is).
    - `linux-x86_64`: `rust.gpui`'s data (`triple`, `vendor`, `rustflags`, `glibc` `2.39`), with Bevy's apt packages: `packages` `libasound2-dev libudev-dev libwayland-dev` (the libraries the binary links); `runtime` ALSA, udev, Wayland's client, xkbcommon and its X11 part, the X11 libraries winit opens (`libx11-6 libx11-xcb1 libxcursor1 libxi6`) and the Vulkan loader; `needed` `libasound.so.2 libudev.so.1 libwayland-client.so.0` and glibc's.
    - `windows-x86_64`: `os` `windows`, `triple` `x86_64-pc-windows-msvc`, `rustflags` `-C target-feature=+crt-static` (no Visual C++ redistributable), `runtime` `[ ]`, and `needed` the DLLs the `.exe` may import, each shipped with Windows 10 and 11. The job compiles with rustup at the build toolchain's exact release.
    - These lists are measured on the runners, by a release of a Bevy 0.20 app with 2D and audio: the inspector prints the libraries and DLLs the binaries name, and the Linux start the packages of the libraries the running app loaded. An app using more of Bevy may need more: the inspector and the start name what is missing.
- `lib.rust.portableDarwin { pkgs, binaries }` returns `{ nativeBuildInputs, postFixup }` to merge into a Darwin derivation's arguments (replacing its own of those two): each of `binaries`, paths relative to `$out` such as `[ "bin/helper" ]`, has the store's libiconv relinked to `/usr/lib/libiconv.2.dylib`, the build fails if one still links a `/nix/store` library, and `autoSignDarwinBinariesHook` re-signs it. `rust.cli` builds its Darwin targets with it, and `rust.gpui` and `rust.bevy` their apps.
- `lib.rust.backend { workspace, crate }` returns `{ package }`.
- `lib.rust.library { workspace, crate }` returns `{ package }`, which installs nothing.

## TypeScript

`lib.typescript.workspace { pkgs, root, exclude ? [ ".types" ], packageDir ? "package" }` is [bunix](https://github.com/noosphere-works/bunix)'s `lib.workspace { pkgs, root, exclude }` (`nodeModules`, `members`, `src`, `mkDerivation`, `bunArgs`, `copyNodeModules`) plus:

- `toolchain`: `bun`, `nodejs` (for the `#!/usr/bin/env node` shims) and `typescript-language-server`. Put it in the dev shell.
- `pkgs`, `root`, `packageDir`: what the pieces below read. A package's directory is `<packageDir>/<package>`, and it must be a workspace member.

Each piece builds in its own copy of the workspace with the `node_modules` tree `bun.lock` names copied in, versioned from its `package.json` at evaluation time (`0.0.0` when it declares none):

- `lib.typescript.web { workspace, package, backendUrls ? { } }` returns `{ package }`: the Vite production build (Vite's own `node_modules/vite/bin/vite.js`, as Vike expects), `dist` as `$out` without `client/.vite` and `assets.json`. Each `backendUrls` attribute is set in the build's environment.
- `lib.typescript.backend { workspace, package }` returns `{ package }`: `bun build <dir>/src/index.ts --target=bun`, the bundle in `$out`.
- `lib.typescript.library { workspace, package, root ? workspace.root, crateDir ? "crate" }` returns `{ name, package }`: a `tsc --build` type check that installs nothing. `name` is `typescript-<package>` where `<root>/<crateDir>/<package>/Cargo.toml` exists, so the Rust crate keeps the plain name, and `<package>` otherwise.
- `lib.typescript.backendUrls { pkgs, backends }`, with `backends` a list of `{ key; config; }`, returns `{ <key> = "https://<app>.fly.dev"; }` for each backend whose `config` (its committed `deploy/fly.toml`) names an `app`. A backend without one is left out.

## Odin

`lib.odin.cli { pkgs, system, root, name, odinDir ? "odin" }` builds the command-line tool in `<root>/<odinDir>/<name>` from that folder alone, with your nixpkgs' `odin` and `-o:speed`. Its `piece.toml` gives the version (`[package] version`, `0.0.0` without one). It returns:

- `package`: `bin/<name>`.
- `release.targets`: the build system's own target, the same build: `linux-x86_64` on `x86_64-linux`, a static binary (Odin writes an object and nixpkgs' musl toolchain links it, with the C library and its maths alone), and `darwin-aarch64` on `aarch64-darwin`, linked against macOS's own libraries. A tool selects no targets and declares no files.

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

`lib.image { flake, piece, kind, port, site ? null, forward ? null }` is the OCI image Fly runs for a piece, built for `x86_64-linux` with `dockerTools.streamLayeredImage`:

- `flake`: the project's flake. `image` reads only `flake.inputs.nixpkgs` and `flake.packages.x86_64-linux.<name>`, so any attribute set of that shape will do.
- `piece`: the package to run.
- `kind`: `rust-backend` (runs `bin/<piece>`), `typescript-backend` (runs `index.js` with bun), `web` (static-web-server on the package's `client`) `bevy-web` (static-web-server on a Bevy app's `client`, `rust.bevy`'s `package`) or `gpui-web` (static-web-server on a gpui app's web build, the `web` that `rust.gpui`'s `package` carries when the app declares one).
- `port`: the port, set as `<PIECE>_PORT`.
- `site`: for a backend, the web package it serves from its own origin, set as `<PIECE>_SITE_ROOT`. `null` or `""` for none.
- `forward`: for `web`, `bevy-web` and `gpui-web`, the path prefixes the image forwards to other Fly apps over the private network, as `{ "/v1/" = "http://magos.internal:3100"; }`. `null` (the default) for none; any other kind refuses one. A prefix is `/` and one or more path segments (letters, digits, `.`, `_`, `~`, `-`), each followed by `/`, and no prefix lies inside another; an upstream is `http://<host>:<port>`.

The static kinds listen on `::` at `port`, answer `/health`, compress responses on the fly, and send `Cache-Control: no-cache` on every response. `web` falls back to `index.html` for a path with no file (a client-side router's page) and marks `/assets/**`, whose names carry content hashes, immutable for a year. `bevy-web` does neither: Bevy's loader would read a fallback page as an asset, and its asset names stay the same across releases. It serves the package's `.br` and `.gz` copies to a browser that accepts them (`compression-static`). `gpui-web` falls back to `index.html`, as `web` does (a conversation's address loads the page), marks nothing immutable, since the web build's files keep their names, and serves the `.br` and `.gz` copies as `bevy-web` does.

A static kind with a `forward` runs Caddy (from your `pkgs`) instead of static-web-server (`lib/image/forward.nix`). It serves the files as above, and sends every request whose path starts with a forwarded prefix to its upstream, path and query unchanged, then passes the answer back without following a redirect. Request and response headers pass as they arrive: `Origin` is never rewritten and `Sec-Fetch-*` never stripped, each `Set-Cookie` stays its own field, `Location`, `Cookie`, `Authorization`, `User-Agent`, `Cache-Control`, `Retry-After` and the application's own fields go through, and the site's `Cache-Control` and compression never touch a forwarded answer. What Caddy adds as a proxy: `Via: 1.1 Caddy` on the request and the answer, the peer's address appended to `X-Forwarded-For`, and `X-Forwarded-Host` when the request has none; `X-Forwarded-Proto` from Fly's proxy passes as it is. Hop-by-hop fields end at each hop, as HTTP requires. The Caddyfile is adapted and validated while the image builds. Compared with static-web-server, compression on the fly is zstd and gzip, without brotli.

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

forge passes it to the jobs that run Nix on the project, and to no other: `plan` (`nix eval`), the piece's `build` and `binary` (`nix build`), and its `windows` compile (cargo's git fetches). Each of those steps sets it, for that step only, as git's `url.https://x-access-token:<token>@github.com/.insteadOf https://github.com/` (through `GIT_CONFIG_COUNT`, which Nix's git fetcher honours) and as Nix's `access-tokens = github.com=<token>` (through `NIX_CONFIG`, for `github:` inputs; it takes the place of the run's own token there). Nix evaluates, and so fetches, in the job's own process, not in the daemon, so the step's environment carries it to both `nix eval` and `nix build`. `publish` never receives it. Without it, the jobs run exactly as before.

For each release target the flake lists under `legacyPackages.<system>.npRelease.<piece>.targets`, the `binary` job builds that target's install prefix, inspects it, and packs the whole prefix as `<piece>-<target>.tar.gz`. The archive has no top-level directory: its members are `./bin/<piece>` (`./bin/<piece>.exe` on Windows) and whatever else the prefix holds, so `tar -xzf <piece>-<target>.tar.gz -C ~/.local` installs it. The prefix is packed from a copy whose files and directories its owner can write, so extracting it never leaves a read-only directory behind. Archives packed by forge 0.1.16 and earlier held `$out/bin` at their root (`./<piece>`); a consumer that extracts `./<piece>` must now extract `./bin/<piece>`. This applies to every kind with targets, flake pieces and hand-listed targets included.

Before any build, `plan` refuses a desktop app whose `npRelease.<piece>.refusal` is set (a Bevy app's, when nixpkgs does not package the `wasm-bindgen` its `Cargo.lock` locks), naming the message, so nothing is built or tagged.

A desktop app (kind `desktop`) is released for `darwin-aarch64`, `linux-x86_64`, `windows-x86_64` and `web`, the last two a Bevy app's; any other target fails the job before it builds. On `darwin-aarch64`, built on the macOS runner, its prefix is the bundle (`passthru.bundle` names it), so `<piece>-darwin-aarch64.tar.gz` holds `./<Title>.app` and nothing else: `tar -xzf <piece>-darwin-aarch64.tar.gz -C /Applications` installs it. Before inspecting it, the job seals the bundle ad hoc with the runner's own codesign, `codesign --force --sign - --timestamp=none <Title>.app`, so signing happens in this one place. The seal takes in each helper tool in `Contents/Helpers/` and each framework as nested code, keeping the ad hoc signatures they were built with. After packing, the job unpacks the archive into a fresh folder and runs `open -n -W --env NO_COLOR=1 --stdout <log> --stderr <log> <Title>.app`. The release fails unless, 20 s later, a process runs the bundle's `Contents/MacOS/<piece>` and its output holds none of the bundle's failure patterns (below); the job then stops it. A Bevy app's bundle holds its `assets/` in `Contents/Resources/`. So the app must open its window when started with no arguments and no configuration. The bundle is not signed with a Developer ID or notarised: Apple Silicon runs it, but a copy downloaded through a browser carries quarantine, and Gatekeeper asks for "Open Anyway" in System Settings before it first runs.

On `linux-x86_64` the prefix is the target's skeleton (the launcher entry, the icon, the declared files) with the binary the job builds outside Nix, since a binary linked in Nix names the store's loader and a glibc newer than any Ubuntu LTS's. `plan` gives the target the caller's `linux_desktop_runner` (Caches and runners, below), and refuses the piece when it is empty. The job needs an x86_64 runner whose glibc is the target's floor, `passthru.native.glibc` (2.39, Ubuntu 24.04's: `blacksmith-8vcpu-ubuntu-2404`), and fails before the build on any other, naming the runner's glibc (`getconf GNU_LIBC_VERSION`); so the build is native, never emulated or cross-compiled, and the start runs on the oldest system the binary supports. It builds `passthru.native`'s toolchain and vendored crates with Nix, apt-installs `native.packages` (the window libraries' development packages), and builds outside the dev shell with the runner's own `cc`, linker and libraries:

```sh
env -i HOME="$HOME" PATH="/usr/bin:/bin:<toolchain>/bin" RUSTC=<toolchain>/bin/rustc \
  CARGO_HOME=<scratch> RUSTFLAGS="<native.rustflags>" \
  <toolchain>/bin/cargo build --locked --offline --config <vendor>/config.toml \
  --target x86_64-unknown-linux-gnu --target-dir <scratch> --package <piece> <native.cargoArgs>
```

The crates come from the vendored set the Nix build used, so the build needs no network and no token for a private git dependency. The binary goes to `bin/<piece>` in the writable copy of the skeleton, which is inspected and packed as `<piece>-linux-x86_64.tar.gz`; `tar -xzf <piece>-linux-x86_64.tar.gz -C ~/.local` installs it, and the launcher entry's `Exec=<piece>` needs `~/.local/bin` on the session's `PATH`. Then the `start` job, on a fresh runner of the same kind, apt-installs only `native.runtime` (the libraries the app loads) and the check's own tools (`xvfb xauth mesa-vulkan-drivers xdotool`), extracts the archive into `~/.local`, and fails unless `ldd bin/<piece>` finds every library and, under `xvfb-run` on Mesa's software rendering, `xdotool search --onlyvisible --class '^<piece>$'` finds a window within 20 s, with no line of the app's output holding one of the target's `native.failures`. The window's class is its app id, the piece's name, which is also the entry's `StartupWMClass`; a Bevy app sets it as its window's `name`. The job prints the packages that hold the libraries the running app had loaded, the evidence for `native.runtime`. The runner image already ships many run-time libraries, so a pass shows the listed packages suffice there, not that the list is complete on a bare system; and a system without fonts shows the window without text. An app that turns off its toolkit's X11 support cannot start under Xvfb and fails here. `publish` waits for `start`.

cargo's arguments after `--package <piece>` are the target's `native.cargoArgs` (`--release` for a gpui app, `--profile bevy-release --bin <piece> --no-default-features` for a Bevy app), and the binary is taken from `target/<triple>/<native.profile>/`.

Every start, of a bundle or of an archive on a fresh runner, runs the app with `NO_COLOR=1`, so its output is plain text, and fails on a line holding one of the target's failure patterns: `native.failures` for an archive, `passthru.failures` for a bundle, `panicked at` when the target names none. A Bevy app's are `panicked at` and ` ERROR `, a line Bevy logs at that level, as a missing asset is; so the asset layout is proven on every platform.

On `windows-x86_64` a desktop app's `.exe` is compiled where Windows builds it, by the `windows` job, on the caller's `windows_runner` (which has no Nix); `plan` refuses the piece when it is empty. `plan` builds `native.toolchain` and reads its release and commit hash from `rustc -vV`; the job installs that release with rustup and fails unless the runner's `rustc -vV` reports the same commit hash. It then runs

```sh
RUSTFLAGS="<native.rustflags>" cargo +<release> build --locked --target <native.triple> --package <piece> <native.cargoArgs>
```

with the crates from their registries, checked by `Cargo.lock`'s checksums; with `NP_GIT_TOKEN` set, it reads private github.com repositories through git's url rewrite, with `CARGO_NET_GIT_FETCH_WITH_CLI=true` so cargo fetches with git. `binary` waits for the `windows` job, builds the target's prefix on its system's runner, places the downloaded `.exe` at `bin/<piece>.exe`, inspects and packs it. `start` then unpacks the archive on a fresh runner of the kind that compiled it, starts `bin\<piece>.exe` with `WGPU_BACKEND=dx12` (a runner without a GPU renders with WARP), `NO_COLOR=1` and `PATH` cut to `C:\Windows\System32;C:\Windows`, its output redirected to files, and fails unless it is still running 20 s later with no failure pattern in its output; then stops it. The player runs `bin\<piece>.exe` from the unpacked folder.

A Bevy app's `web` target is its site, built in Nix, inspected and packed as `<piece>-web.tar.gz`; it is not started.

The inspector is `lib.release.inspect { pkgs }`, a program run as `forge-release-inspect <target> <prefix> <piece> <kind>`, where `kind` is the piece's kind as `np release` dispatched it (`cli`, `desktop`, `backend`, `web`, `library`, `flake` or `unknown`); a desktop app's Linux prefix takes two more arguments, `forge-release-inspect linux-x86_64 <prefix> <piece> desktop <glibc> <needed>`, the target's `passthru.native.glibc` and its `needed` list joined by spaces, and its Windows prefix one, `forge-release-inspect windows-x86_64 <prefix> <piece> desktop <needed>`, the DLLs it may import. The job builds it from the forge the project's flake locks (`flake.inputs.forge`, with the flake's `nixpkgs`), so its rules move with that input; a lock from before it existed fails the job with "the flake's forge has no `lib.release.inspect`: update the forge input", and nothing is packed. It judges every file in the prefix by `file`'s reading, and refuses the target, listing each problem by its path:

- The prefix holds `bin/<piece>` (`bin/<piece>.exe` on Windows), and regular files and directories only: no symlinks.
- An ELF file belongs to `linux-x86_64` only: x86-64, no program interpreter (static), no `/nix/store` in its program headers or dynamic section.
- A Mach-O file belongs to the Darwin targets only: it holds the target's architecture (`lipo -archs`), links no `/nix/store` library (`otool -L`), has no `LC_RPATH` into `/nix/store` (`otool -l`), and passes `codesign -v`. `codesign` comes from `PATH` (the runner's `/usr/bin/codesign`); `otool` and `lipo` ship with the inspector on Darwin only, so a Mach-O file is inspected on macOS alone.
- A PE file belongs to `windows-x86_64` only: PE32+ x86-64, importing (`objdump -p`) no mingw runtime DLL (`libwinpthread-1.dll`, `libgcc_s_seh-1.dll`, `libstdc++-6.dll`, …) unless that DLL ships in the same directory, where Windows finds it.
- Any other file has no `#!` line naming `/nix/store`; one that is not executable has no `/nix/store` in its text. An executable is not searched beyond its `#!` line, since a Rust binary embeds the paths of its vendored sources.

For kind `desktop` the target must be `darwin-aarch64`, `linux-x86_64`, `windows-x86_64` or `web`, and `web` is a desktop app's alone. On `darwin-aarch64` the bundle takes the place of `bin/<piece>`, and these rules replace the Mach-O rule above; the rest hold as for any kind:

- The prefix holds exactly one entry, `<Title>.app`, a directory whose title is 1 to 15 characters, none of `\ : * ? " < > |` and no control character.
- `Contents/Info.plist` holds every key forge writes, each with its type: `CFBundleExecutable` (the piece's name), `CFBundleIdentifier` (letters, digits and `-` in two or more parts joined by `.`), `CFBundleName` and `CFBundleDisplayName` (the title), `CFBundleShortVersionString` and `CFBundleVersion` (equal), `CFBundlePackageType` `APPL`, `CFBundleIconFile` `AppIcon` (with `Contents/Resources/AppIcon.icns` present), `CFBundleInfoDictionaryVersion` `6.0`, `LSMinimumSystemVersion` and `NSHighResolutionCapable` true. `plutil` reads it.
- `Contents/MacOS/` holds the executable, `<piece>`, and nothing else.
- codesign does not police where code lies, so every Mach-O file must lie in `Contents/MacOS/`, flat in `Contents/Helpers/`, or under `Contents/Frameworks/`. Each holds `arm64`, links only macOS's libraries (`/usr/lib/`, `/System/Library/`) or the bundle's own (`@rpath/`, `@executable_path/`, `@loader_path/`) by `otool -L`, has no `LC_RPATH` into `/nix/store`, and needs no macOS newer than `LSMinimumSystemVersion` (its `minos`).
- The bundle passes `codesign --verify --deep --strict`, which checks the seal and every nested code's signature; `codesign` and `plutil` come from `PATH`, the runner's own.

On `linux-x86_64` the prefix also holds the launcher entry `share/applications/<piece>.desktop` and the icon `share/icons/hicolor/512x512/apps/<piece>.png`, and `bin/<piece>` is judged by these rules in place of the ELF rule above; every other file, an ELF file included, is judged as for any kind:

- It is an x86-64 position-independent executable (ELF type `DYN`) whose program interpreter is `/lib64/ld-linux-x86-64.so.2`.
- Its dynamic section has no `RUNPATH` or `RPATH`: its libraries come from the system.
- Every `NEEDED` library is in `<needed>`.
- No `GLIBC_` version it needs (`readelf -V`) is newer than `<glibc>`.
- No string in it (`strings -a`) names `/nix/store`: a panic location of a vendored crate or of std included, which is why the job builds with a toolchain without `rust-src` and remaps the vendored crates.

On `windows-x86_64` a desktop app's `bin/<piece>.exe` is judged by these rules in place of the PE rule above, and it is the only PE file the prefix may hold:

- It is PE32+ x86-64 with the Windows GUI subsystem (`objdump -p`): a desktop app opens no console window.
- Every DLL it imports is in `<needed>`, compared without case.

On `web` the prefix is a site, judged by these rules alone:

- It holds `index.html`, `<piece>.js` and `<piece>_bg.wasm`, which begins with the WebAssembly magic (`\0asm`).
- It holds no ELF, Mach-O or PE file, and no symlink.
- No file names `/nix/store` anywhere in it, the wasm included.

For a desktop app's Linux and Windows binaries the inspector also prints the libraries or DLLs the binary names, the evidence for `needed`.

forge never rewrites or re-signs a file it did not build: a declared file that fails is the provider's to make portable.

To change a recipe, see [CONTRIBUTING.md](CONTRIBUTING.md).

## Caches and runners

The Rust toolchain comes prebuilt from [nix-community.cachix.org](https://nix-community.cachix.org): fenix keeps its own nixpkgs, so its paths are the ones that cache serves, and the release and image jobs trust it. Release builds use only `cargo`, `rustc` and `rust-std`; the dev shell's toolchain adds clippy, rust-analyzer, rust-src and nightly rustfmt.

The dependency build sees every workspace member at version 0.0.0, so a release's version bump does not change it: only a dependency change rebuilds the dependencies. A path dependency on a workspace member must therefore carry no `version` requirement. A crate the root `Cargo.toml` patches with a path (`[patch.crates-io] <name> = { path = "…" }`) is not a member: it stands in for a registry crate at that crate's version, which registry crates built in the dependency build may require, so it keeps its version and its sources there.

A project gives the release and image jobs its runners, and can give them its own binary cache. Both are read from the caller's GitHub settings and paid for by the caller: forge names no cache and no runner of its own. The cache is optional; the runners are not. Each release job runs on the runner its input names, or, when the input is empty, on the one the matching variable names (a called workflow reads its caller's variables; forge's own release, dispatched in this repository, passes no inputs and reads this repository's). `plan` runs on the Linux runner, so with both empty the run fails before it starts; `plan` refuses a piece whose targets need an empty macOS, Windows or Linux desktop runner, naming the input and the variable.

| Setting | Kind | Holds |
| --- | --- | --- |
| `NP_NIX_CACHE` | variable | An S3-compatible cache, e.g. `s3://<bucket>?endpoint=<account>.r2.cloudflarestorage.com&region=auto` for Cloudflare R2 |
| `NP_NIX_CACHE_PUBLIC_KEY` | variable | The cache's public key, `<name>:<base64>` (from `nix key convert-secret-to-public`) |
| `NP_NIX_CACHE_ACCESS_KEY_ID`, `NP_NIX_CACHE_SECRET_ACCESS_KEY` | secrets | A token that may read and write that bucket only |
| `NP_NIX_CACHE_SIGNING_KEY` | secret | The secret key every uploaded path is signed with (`nix key generate-secret --key-name <name>`) |
| `NP_LINUX_RUNNER` | variable | The Linux runner (`linux_runner`), e.g. `blacksmith-8vcpu-ubuntu-2404`: `plan`, `build`, `publish`, every Linux target but a desktop app's, and forge's own `check` |
| `NP_MACOS_RUNNER` | variable | The macOS runner (`macos_runner`), e.g. `blacksmith-6vcpu-macos-15`: every darwin target |
| `NP_WINDOWS_RUNNER` | variable | The Windows runner (`windows_runner`), e.g. `blacksmith-8vcpu-windows-2025`: a desktop app's Windows compile and start |
| `NP_LINUX_DESKTOP_RUNNER` | variable | The runner for a desktop app's Linux build and start (`linux_desktop_runner`): x86_64, with the target's glibc floor, `blacksmith-8vcpu-ubuntu-2404` for 2.39 |
| `NP_FREE_RUNNER_DISK` | variable | `true` to delete the Linux runner's preinstalled toolchains first, for a large build on a runner with little free disk; otherwise skipped |

np's emitted `release.yml` passes the variables to `release.yml` (`nix_cache`, `nix_cache_public_key`, `linux_runner`, `macos_runner`, `windows_runner`, `linux_desktop_runner`, `free_runner_disk`) with `secrets: inherit`, and its `image.yml` reads them itself. With the cache set, the jobs read it; with the two token secrets too, the Nix daemon reads it with that token; with the signing key as well, a post-build hook signs and uploads every path a job builds, the compiled dependencies included, compressed with zstd. Set the variables and secrets at the organisation to share one cache across its repositories; Nix never deletes from the bucket, so give it an expiry rule.

## License

MIT, see [LICENSE.md](LICENSE.md).
