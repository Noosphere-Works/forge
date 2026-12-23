# Contributing

forge's product is `flake.lib` (`lib/`). The root `flake.nix` exposes it, the release build gate and the checks in `check/`: two that build and run the prebuilt tools np pins, one that runs a forwarding image's server, one that builds and runs an Odin tool, and one that holds the release workflows' routes together.

## Layout

- `lib/` — the recipes a project calls as `forge.lib`, one module per attribute of `lib/default.nix`. A module with parts is a directory whose `default.nix` is the module and whose other files are its parts (`image/` with `forward.nix`, `release/` with `inspect.sh`, `rust/`); a module of one file stays a file (`odin.nix`, `postgres.nix`, `tools.nix`, `typescript.nix`). In `rust/`, `default.nix` holds the workspace and wires the recipes (`cli.nix`, `backend.nix`, `library.nix`, and `desktop/` with one directory per engine, `gpui/` with its web build `web.nix` and `bevy/`, and what both share in `desktop/default.nix`); the helpers they share lie in files named for their concern (`manifest.nix`, `targets.nix`, `files.nix`, `darwin.nix`), as do the workspace's parts (`window-platform.nix`, `wasm-bindgen.nix`, `cross.nix`). A recipe reads the manifest keys it needs and leaves their validation to np.
- `piece/forge/` — the releasable piece: `piece.toml`, and notes under `release/`.
- `check/` — the checks: `default.nix` returns the `checks` attribute set the flake exposes, and every check's script lies beside it (the forward check's `image-forward.sh` and its stand-in upstream `upstream.py`, the route check's `release-routes.sh`; below).
- `flake.nix` — `checks` (from `check/`) on `x86_64-linux` and `aarch64-darwin`, plus `packages.forge` and empty `legacyPackages.npRelease.forge.targets` so `np release` can publish the note. `nixpkgs` here serves the checks, the formatter and fenix; a project passes its own `pkgs`.
- `.github/workflows/` — `check.yml` runs the checks; `release.yml` and the per-piece `release-piece-<route>.yml` are the reusable release workflows a project calls at the forge tag it pins. This repository dispatches `release.yml` locally.
- `.github/actions/` — the release jobs' steps, one composite action per job (`release-build`, `release-windows`, `release-binary`, `release-start`, `release-publish`) and the Nix setup two of them share (`release-nix`).

## Checks

`nix flake check` builds SurrealDB and the Supabase CLI from the pins np prescribes with `lib.tools` and runs them (`surreal version`, `supabase --version`), on `x86_64-linux` and `aarch64-darwin`. Each has failed on a real defect in its Linux recipe: the Supabase CLI's binary could not start without its ELF loader patched to Nix's glibc, and SurrealDB's binary needed `libstdc++` and `libgcc_s` for `autoPatchelfHook`. `image-forward` runs the server of a forwarding image (`lib/image/forward.nix`) with a stand-in upstream on loopback and checks the forward's rules (`check/image-forward.sh`, `check/upstream.py`): the request's headers reach the upstream unchanged, `Origin`, `Sec-Fetch-*`, `Cookie` and `Authorization` among them; each `Set-Cookie` stays its own field; a 303 reaches the client with its `Location` and is not followed; the upstream's `Cache-Control` is not replaced by the site's; and the site's page, fallback, immutable assets and `/health` are still served. A rewritten header there would make the upstream refuse a sign-in (a foreign `Origin` is answered 403), which nothing else would show before a deploy. `odin` builds a small tool (`check/odin/hello`) with `lib.odin.cli` and runs it, and on `x86_64-linux` holds its release target to the release inspector: its static link is forge's own, and only a Linux build proves it. No other recipe has a check here.

CI runs `nix flake check` on the Linux runner the organisation's `NP_LINUX_RUNNER` variable names, so it checks the `x86_64-linux` tools. Packing archives is `np release` on a consumer: the job copies each target's prefix, seals a desktop app's bundle, runs `lib.release.inspect` from the consumer's locked forge on every file in it (README, Release), and packs it whole. It runs no CLI; it starts a desktop app once from the packed archive (the bundle in the macOS job, the Linux archive on a fresh runner under Xvfb). A desktop app's Linux binary is built by the release job itself, outside Nix on the caller's `linux_desktop_runner`, an Ubuntu 24.04 runner whose glibc is the floor, so only a dispatched release proves that build, its inspection and its start end to end. `x86_64-darwin` is not a system: nixpkgs unstable no longer instantiates it; the Intel Mac archive is `darwin-x86_64` on Apple Silicon.

## Versions

The releasable piece is `piece/forge/piece.toml`. `np release draft forge <level>` bumps that version and writes `piece/forge/release/vX.Y.Z/note.md`. The Git tag is `vX.Y.Z`. A release publishes that note; it ships no archives. np pins the tag in the input it emits. A project's `.github/workflows/release.yml` calls this repository's `release.yml` at that same tag (`uses: noosphere-works/forge/.github/workflows/release.yml@<tag>`). The per-piece workflows stay here: a relative `uses:` inside the called workflow resolves to this repository at that ref. `actions/checkout` in those jobs checks out the calling project; a second checkout fetches `.github/actions` from this repository at `job.workflow_sha`, the commit of the workflow defining the job, into `.forge-release`, and the job runs its action from there, so the steps move with the tag the project pins.

`plan` routes each piece to the per-piece workflow that holds exactly the jobs it runs, so no job inside a piece is skipped: `release-piece-note.yml` (`build`, `publish`) for a piece with no targets, `release-piece-targets.yml` (adds `binary`), `release-piece-started.yml` (adds `start`) and `release-piece-windows.yml` (adds `windows`). `release.yml` has one caller job per workflow, a matrix over the tags routed to it, with a literal name, since GitHub shows a skipped job's name unevaluated; an unused workflow shows one skipped row. `plan`'s route table, its outputs, the caller jobs and the workflows' jobs must agree, and the flake check `release-routes` (`check/release-routes.sh`) fails when they do not, since GitHub drops a route nothing declares and calls without an error. A route that does not exist, or one whose workflow does not hold exactly the piece's jobs, fails `plan`, naming the workflow that would fit. actionlint 1.7.12 does not know `job.workflow_*`, so `.github/actionlint.yaml` ignores that one message in the per-piece workflows.

The release workflows take one secret, `NP_GIT_TOKEN`, optional (README, Release). `release.yml` declares it, uses it in `plan` and passes it to the per-piece workflows, which use it in `build`, `windows` and `binary` and never in `publish`. A step that runs Nix on the project sets it, when it is not empty, as git's env config (`GIT_CONFIG_COUNT`, a `url.<token URL>.insteadOf` rewrite) and as `NIX_CONFIG`'s `access-tokens`, then unsets the variable. Both are needed: Nix's git fetcher (crane's `builtins.fetchGit` of a cargo git dependency) ignores `access-tokens`, and the `github:` fetcher ignores git's config. This repository has no such secret, so its own dispatch runs without it. On Linux runners, the `build` and `binary` jobs first delete preinstalled toolchains no forge job uses (dotnet, Android, GHC, Swift, Boost, the hosted tool cache) so crane's dependency build has the disk to finish; macOS runners skip that step.

## Toolchain pin

fenix does not follow `nixpkgs`: its toolchain paths must stay the ones nix-community.cachix.org serves. Move the fenix input only to a revision that cache has built (its `stable.rustc-unwrapped` narinfo answers 200), or every consumer assembles the toolchain again.

## Release inspector

The `binary` job (`release-binary`) builds the inspector from the released commit, with the forge its project pins, from a recipe it writes to `$RUNNER_TEMP/inspect.nix` (`FLAKE` is `git+file://<checkout>?rev=<sha>&shallow=1`, `SYSTEM` the runner's), then runs it on a writable copy of the target's prefix:

```sh
inspector=$(nix build --impure --expr "import \"$RUNNER_TEMP/inspect.nix\"" --no-link --print-out-paths)
"$inspector/bin/forge-release-inspect" "$TARGET" "$prefix" "$PIECE" "$KIND"
```

To try it on a prefix by hand: `nix build --impure --expr 'let forge = builtins.getFlake (toString ./.); in forge.lib.release.inspect { pkgs = forge.inputs.nixpkgs.legacyPackages.${builtins.currentSystem}; }'` from this repository, then `result/bin/forge-release-inspect <target> <prefix> <piece> <kind>`. A desktop app's bundle is sealed first, as the job seals it: `codesign --force --sign - --timestamp=none <prefix>/<Title>.app`.

## Image workflow

np's image workflow builds `lib.image` from the released commit, with the forge its project pins:

```sh
nix build --impure --expr '
  let
    flake = builtins.getFlake (builtins.getEnv "FLAKE");
    forward = builtins.getEnv "FORWARD";
  in
  flake.inputs.forge.lib.image ({
    inherit flake;
    piece = builtins.getEnv "PIECE";
    kind = builtins.getEnv "KIND";
    port = builtins.getEnv "PORT";
    site = builtins.getEnv "SITE";
  } // (if forward == "" then { } else { forward = builtins.fromJSON forward; }))'
```

`FORWARD` is the JSON object of a web's forwarded prefixes and their upstreams. np passes `forward` only when it is set, so a forge from before `forward` still builds every image without one.
