# The Rust recipes: a Cargo workspace built with crane and a fenix toolchain,
# and each crate's piece. np's `rust/` and `piece/rust-*.nix` flake fragments,
# with the crate's name as an argument.
#
# This file holds the workspace and wires the recipes; each recipe lives in
# a file of its own, given the helpers the recipes share, which live in
# files named for their concern (`manifest.nix`, `targets.nix`,
# `files.nix`, `darwin.nix`), as do the workspace's parts
# (`window-platform.nix`, `wasm-bindgen.nix`, `cross.nix`).
{ inputs }:
let
  # Reading a crate's own `Cargo.toml` (`manifest.nix`).
  inherit (import ./manifest.nix)
    crateManifest
    pieceArgs
    manifestValue
    engineOf
    ;

  # The Darwin relink and re-sign of a binary (`darwin.nix`).
  portableDarwin = import ./darwin.nix;

  # The release targets (`targets.nix`).
  inherit (import ./targets.nix { inherit manifestValue; })
    knownTargets
    nativeTargets
    selectTargets
    ;

  # A piece's declared files (`files.nix`).
  inherit (import ./files.nix { inherit knownTargets; })
    placeFunction
    checkFiles
    ;

  # What every recipe takes from this file.
  helpers = {
    inherit
      crateManifest
      pieceArgs
      portableDarwin
      knownTargets
      nativeTargets
      manifestValue
      selectTargets
      placeFunction
      checkFiles
      ;
  };
in
{
  inherit portableDarwin;

  # The Cargo workspace at `root`, its crates under `crateDir`, built for
  # `system` with `pkgs`. Its shared builds leave out the desktop apps,
  # which `window` names with what their windows need.
  workspace =
    {
      pkgs,
      system,
      root,
      crateDir ? "crate",
    }:
    let
      fenixPkgs = inputs.fenix.packages.${system};
      # With a Bevy app in the workspace, or a gpui app that declares a web
      # build, the dev toolchain also carries the `wasm32-unknown-unknown`
      # std the web build compiles against.
      toolchain = fenixPkgs.combine (
        [
          (fenixPkgs.stable.withComponents [
            "cargo"
            "clippy"
            "rust-analyzer"
            "rust-src"
            "rustc"
          ])
          fenixPkgs.complete.rustfmt
        ]
        ++ pkgs.lib.optional (
          bevyMembers != [ ] || webMembers != [ ]
        ) fenixPkgs.targets."wasm32-unknown-unknown".stable.rust-std
      );
      # What a build needs and nothing else: these components are the ones
      # nix-community.cachix.org serves prebuilt for fenix's own nixpkgs, so a
      # runner fetches them instead of assembling them. The dev shell's
      # `toolchain` adds rust-analyzer, rust-src and nightly rustfmt.
      buildComponents = [
        "cargo"
        "rustc"
        "rust-std"
      ];
      buildToolchain = fenixPkgs.stable.withComponents buildComponents;
      craneLib = (inputs.crane.mkLib pkgs).overrideToolchain buildToolchain;
      # Keep the sources and fixtures each crate embeds or reads (templates,
      # SurrealQL, guides) beside the cargo files: all of its `src/` and `tests/`.
      sourceFilter =
        path: type:
        craneLib.filterCargoSources path type
        || builtins.match ".*/${pkgs.lib.escapeRegex crateDir}/[^/]+/(src|tests)/.*" path != null;
      src = pkgs.lib.cleanSourceWith {
        name = "source";
        src = pkgs.lib.cleanSource root;
        filter = sourceFilter;
      };
      commonArgs = {
        inherit src;
        strictDeps = true;
        # Packages build without running the tests; `np check` runs them.
        doCheck = false;
      };
      # The dependency build sees every workspace member at version 0.0.0, so
      # a release's version bump (in `Cargo.toml` and `Cargo.lock`) leaves its
      # derivation, and every cache of it, intact: only a dependency change
      # rebuilds the dependencies. It all happens during evaluation, since
      # crane fixes the dummy source's inputs there. Cargo fingerprints a
      # dependency by its own identity, not its dependents', so the real build
      # reuses these artifacts.
      unversioned =
        path:
        craneLib.filters.cargoTomlDefault path
        &&
          path != [
            "package"
            "version"
          ]
        &&
          path != [
            "workspace"
            "package"
            "version"
          ];
      # `Cargo.lock` with each workspace member (a package without `source`)
      # at 0.0.0.
      # The crates the root `Cargo.toml` patches with a path
      # (`[patch.<registry>] <name> = { path = … }`): each stands in for a
      # registry crate at that crate's version, so it keeps its version and
      # its sources in the dependency build, where a registry crate built
      # there may compile against it.
      patchedPaths = pkgs.lib.concatMap (
        registry:
        pkgs.lib.concatLists (
          pkgs.lib.mapAttrsToList (
            name: spec: pkgs.lib.optional (spec ? path) { inherit name; inherit (spec) path; }
          ) registry
        )
      ) (pkgs.lib.attrValues ((builtins.fromTOML (builtins.readFile (root + "/Cargo.toml"))).patch or { }));
      patchedNames = map (patched: patched.name) patchedPaths;
      normalisedLock =
        lockSrc:
        let
          blocks = pkgs.lib.splitString "\n[[package]]\n" (builtins.readFile (lockSrc + "/Cargo.lock"));
          nameOf =
            block:
            let
              line = pkgs.lib.findFirst (pkgs.lib.hasPrefix "name = \"") "" (pkgs.lib.splitString "\n" block);
            in
            pkgs.lib.removeSuffix "\"" (pkgs.lib.removePrefix "name = \"" line);
          member =
            block:
            !(pkgs.lib.hasInfix "\nsource = " ("\n" + block)) && !(builtins.elem (nameOf block) patchedNames);
          normalise =
            block:
            if member block then
              pkgs.lib.concatMapStringsSep "\n" (
                line: if pkgs.lib.hasPrefix "version = \"" line then "version = \"0.0.0\"" else line
              ) (pkgs.lib.splitString "\n" block)
            else
              block;
        in
        builtins.toFile "Cargo.lock" (
          pkgs.lib.concatStringsSep "\n[[package]]\n" (
            [ (builtins.head blocks) ] ++ map normalise (builtins.tail blocks)
          )
        );
      # The dependencies of `args` built with `lib`, named and versioned so
      # that nothing but the dependencies themselves changes the derivation.
      dependenciesOf =
        lib: args:
        lib.buildDepsOnly (
          args
          // {
            pname = "workspace";
            version = "0.0.0";
            # `dummySrc` takes its place; crane warns when both are given.
            src = null;
            dummySrc = lib.mkDummySrc {
              # Everything but `Cargo.lock`, which comes normalised.
              src = pkgs.lib.cleanSourceWith {
                inherit (args) src;
                filter = path: _type: baseNameOf path != "Cargo.lock";
              };
              cargoLock = normalisedLock args.src;
              cleanCargoTomlFilter = unversioned;
              # A patched crate whole, as it is: its version and its sources.
              extraDummyScript = pkgs.lib.concatMapStrings (patched: ''
                chmod -R u+w $out/${patched.path}
                rm -rf $out/${patched.path}
                cp -R ${args.src}/${patched.path} $out/${patched.path}
                chmod -R u+w $out/${patched.path}
              '') patchedPaths;
            };
            # Vendored from the real source: crane would otherwise vendor from
            # `dummySrc` and build it during evaluation. The vendored crates do
            # not include the workspace's own, so a version bump leaves them alone.
            cargoVendorDir = lib.vendorCargoDeps { inherit (args) src; };
          }
        );
      # Each member's `Cargo.toml`, at a path the root `Cargo.toml` lists
      # under `[workspace] members`, as np reads them.
      memberManifests = map (
        member: builtins.fromTOML (builtins.readFile (root + "/${member}/Cargo.toml"))
      ) ((builtins.fromTOML (builtins.readFile (root + "/Cargo.toml"))).workspace.members or [ ]);
      # The desktop apps, by package name: the members whose manifest has
      # `[package.metadata.np.desktop]`, the key np detects the kind by. Its
      # presence decides, whatever its value.
      desktopManifests = builtins.filter (
        toml: (toml.package.metadata.np or { }) ? desktop
      ) memberManifests;
      desktopMembers = map (toml: toml.package.name) desktopManifests;
      # The desktop apps whose engine is Bevy.
      bevyMembers = map (toml: toml.package.name) (
        builtins.filter (toml: engineOf toml == "bevy") desktopManifests
      );
      # The gpui apps that declare a web build, `[package.metadata.np.web]`.
      webMembers = map (toml: toml.package.name) (
        builtins.filter (toml: engineOf toml == "gpui" && toml.package.metadata.np ? web) desktopManifests
      );
      # The arguments of the shared, workspace-wide builds. They leave every
      # desktop app out (`--workspace` and an `--exclude` for each), so no
      # sibling's build compiles a window toolkit. Without a desktop app they
      # are `commonArgs`, and every derivation is what it was before the
      # desktop kind: the root's default members, all of them when the root
      # names none.
      sharedArgs =
        if desktopMembers == [ ] then
          commonArgs
        else
          commonArgs
          // {
            cargoExtraArgs =
              "--locked --workspace"
              + pkgs.lib.concatMapStrings (member: " --exclude ${pkgs.lib.escapeShellArg member}") desktopMembers;
          };
      cargoArtifacts = dependenciesOf craneLib sharedArgs;
      # What a desktop app's window needs, by engine, on each system it
      # builds on (`window-platform.nix`).
      windowPlatform = import ./window-platform.nix { inherit pkgs system; };
      # What the windows of `engines` need together: each list the union of
      # theirs in order, each entry once.
      windowInputs =
        engines:
        let
          sets = map (engine: windowPlatform.engines.${engine}) engines;
          union = name: pkgs.lib.unique (builtins.concatMap (set: set.${name}) sets);
        in
        {
          nativeBuildInputs = union "nativeBuildInputs";
          buildInputs = union "buildInputs";
          runEnvironment = windowPlatform.runEnvironment (union "libraries");
          testEnvironment = windowPlatform.testEnvironment (union "libraries");
          runPath = windowPlatform.runPath (union "libraries");
          linkRunPath = windowPlatform.linkRunPath (union "libraries");
        };
      # The dev shell carries the engines present: Bevy's set when there is
      # a Bevy app, gpui's when there is another desktop app or no Bevy app.
      # So a workspace without a Bevy app carries gpui's set alone, as it
      # did before engines, and a Bevy-only workspace no gpui library.
      carriedWindow = windowInputs (
        pkgs.lib.optional (
          builtins.length desktopMembers > builtins.length bevyMembers || bevyMembers == [ ]
        ) "gpui"
        ++ pkgs.lib.optional (bevyMembers != [ ]) "bevy"
      );
      # The `wasm-bindgen` CLI a web build runs, at the version `Cargo.lock`
      # locks (`wasm-bindgen.nix`).
      wasmBindgen = import ./wasm-bindgen.nix { inherit pkgs root; };
      # The cross targets' package sets and toolchains (`cross.nix`).
      inherit
        (import ./cross.nix {
          inherit
            pkgs
            system
            fenixPkgs
            buildComponents
            ;
        })
        windowsPkgs
        windows-toolchain
        muslPkgs
        musl-toolchain
        wasm-toolchain
        appleX86-toolchain
        ;
    in
    {
      inherit
        pkgs
        system
        root
        crateDir
        fenixPkgs
        toolchain
        buildToolchain
        craneLib
        sourceFilter
        src
        commonArgs
        cargoArtifacts
        dependenciesOf
        ;
      windows = {
        pkgs = windowsPkgs;
        toolchain = windows-toolchain;
        craneLib = (inputs.crane.mkLib windowsPkgs).overrideToolchain (_: windows-toolchain);
        commonArgs = {
          inherit src;
          CARGO_BUILD_TARGET = "x86_64-pc-windows-gnu";
          strictDeps = true;
          doCheck = false;
        };
      };
      musl = {
        pkgs = muslPkgs;
        toolchain = musl-toolchain;
        craneLib = (inputs.crane.mkLib muslPkgs).overrideToolchain (_: musl-toolchain);
        commonArgs = {
          inherit src;
          CARGO_BUILD_TARGET = "x86_64-unknown-linux-musl";
          CARGO_BUILD_RUSTFLAGS = "-C target-feature=+crt-static";
          strictDeps = true;
          doCheck = false;
        };
      };
      wasm = {
        toolchain = wasm-toolchain;
        craneLib = (inputs.crane.mkLib pkgs).overrideToolchain (_: wasm-toolchain);
      };
      appleX86 = {
        toolchain = appleX86-toolchain;
        craneLib = (inputs.crane.mkLib pkgs).overrideToolchain (_: appleX86-toolchain);
        commonArgs = {
          inherit src;
          CARGO_BUILD_TARGET = "x86_64-apple-darwin";
          strictDeps = true;
          doCheck = false;
        };
      };
      defaultPackage = craneLib.buildPackage (
        sharedArgs
        // {
          inherit cargoArtifacts;
        }
      );
      # The desktop apps and what their windows need, for a project's dev
      # shell to take: `inputsFrom = [ window.devInputs ]`,
      # `window.runEnvironment` given to window processes people run alone,
      # and `window.testEnvironment` to tests alone.
      window = {
        members = desktopMembers;
        # A shell used only to carry the inputs: never entered or built.
        # On Linux it also carries the hook that links the run path into
        # what cargo builds there.
        devInputs = pkgs.mkShell {
          name = "window-inputs";
          nativeBuildInputs = carriedWindow.nativeBuildInputs ++ carriedWindow.linkRunPath;
          inherit (carriedWindow) buildInputs;
        };
        inherit (carriedWindow) runEnvironment testEnvironment;
        # Each engine's own set, whatever the workspace holds: `rust.gpui`
        # builds a gpui app with gpui's alone.
        engines =
          let
            engine = name: removeAttrs (windowInputs [ name ]) [ "linkRunPath" ];
          in
          {
            gpui = engine "gpui";
            bevy = engine "bevy";
          };
      };
      inherit wasmBindgen;
    };

  cli = import ./cli.nix helpers;
  inherit (import ./desktop helpers) gpui bevy;
  backend = import ./backend.nix helpers;
  library = import ./library.nix helpers;
}
