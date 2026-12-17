# The Rust recipes: a Cargo workspace built with crane and a fenix toolchain,
# and each crate's piece. np's `rust/` and `piece/rust-*.nix` flake fragments,
# with the crate's name as an argument.
#
# This file holds the workspace and the helpers the recipes share; each
# recipe lives in a file of its own, given those helpers.
{ inputs }:
let
  # A crate's `Cargo.toml`: its path in the workspace, and its contents read
  # at evaluation time.
  crateManifest =
    workspace: crate:
    let
      path = "${workspace.crateDir}/${crate}/Cargo.toml";
    in
    {
      inherit path;
      toml = builtins.fromTOML (builtins.readFile (workspace.root + "/${path}"));
    };

  # A crate's own build arguments: `--package <crate>` from the whole
  # workspace source with the workspace's shared dependency artifacts.
  pieceArgs =
    workspace: crate: manifest:
    let
      version = manifest.toml.package.version or null;
    in
    workspace.commonArgs
    // {
      inherit (workspace) cargoArtifacts;
      pname = crate;
      # The crate's own version, read at evaluation time; `0.0.0` when it
      # inherits the workspace's.
      version = if builtins.isString version then version else "0.0.0";
      cargoExtraArgs = "--locked --package ${crate}";
    };

  # The Darwin recipe, as attributes to merge into a derivation's arguments:
  # in each of `binaries` (paths relative to `$out`) the store's libiconv is
  # relinked to macOS's own, the build fails if one still links a Nix store
  # library, and `autoSignDarwinBinariesHook` re-signs them after the
  # relink. The attributes replace `nativeBuildInputs` and `postFixup`.
  portableDarwin =
    { pkgs, binaries }:
    {
      nativeBuildInputs = [ pkgs.darwin.autoSignDarwinBinariesHook ];
      postFixup = builtins.concatStringsSep "" (
        map (binary: ''
          for library in $(otool -L "$out/${binary}" | awk '/\/nix\/store\/.*\/libiconv/ { print $1 }'); do
            install_name_tool -change "$library" /usr/lib/libiconv.2.dylib "$out/${binary}"
          done

          if otool -L "$out/${binary}" | tail -n +2 | grep -q /nix/store/; then
            echo "$out/${binary} still links a Nix store library:" >&2
            otool -L "$out/${binary}" >&2
            exit 1
          fi
        '') binaries
      );
    };

  # Every release target forge knows, and each build system's own target,
  # whose files `package` takes.
  knownTargets = [
    "darwin-aarch64"
    "darwin-x86_64"
    "linux-x86_64"
    "windows-x86_64"
  ];
  nativeTargets = {
    x86_64-linux = "linux-x86_64";
    aarch64-darwin = "darwin-aarch64";
  };

  # A path with an empty, `.` or `..` component, or none at all.
  badPath =
    lib: path:
    builtins.any (
      component:
      builtins.elem component [
        ""
        "."
        ".."
      ]
    ) (lib.splitString "/" path);

  # A crate whose manifest has `[package.metadata.np.desktop]`: a desktop
  # app, as np detects the kind. The key's presence decides, whatever its
  # value.
  isDesktop = manifest: (manifest.toml.package.metadata.np or { }) ? desktop;

  # What a recipe that is not a desktop app's says to a desktop app's
  # manifest: the recipe np builds it with, for its engine.
  desktopRecipe =
    manifest:
    if engineOf manifest.toml == "bevy" then
      "build it with `rust.bevy`, as np does for a crate whose desktop key sets `engine = \"bevy\"`"
    else
      "build it with `rust.desktop`, as np does for a crate with that key";

  # A desktop app's engine, from `engine` in its
  # `[package.metadata.np.desktop]` table: `"bevy"`, or `"gpui"` for
  # anything else, an absent key included (np's doctor reports an unknown
  # value).
  engineOf =
    toml:
    let
      declaration = toml.package.metadata.np.desktop or null;
    in
    if builtins.isAttrs declaration && (declaration.engine or "gpui") == "bevy" then "bevy" else "gpui";

  # The release targets of a piece, from `offered` (what this build system
  # builds, by target name): the `targets` argument, else the manifest's
  # `[package.metadata.np] targets`, else every one offered. Each name must
  # be one of `known`; a name this system does not build is left out.
  selectTargets =
    {
      lib,
      recipe,
      noun,
      known,
      offered,
      targets,
      manifest,
    }:
    let
      valid = builtins.concatStringsSep ", " known;
      declared = manifest.toml.package.metadata.np.targets or null;
      # The argument wins over the manifest's declaration.
      chosen =
        if targets != null then
          targets
        else if declared == null then
          null
        else if !(builtins.isList declared && builtins.all builtins.isString declared) then
          throw "${recipe}: `[package.metadata.np] targets` in ${manifest.path} must be a list of target names from: ${valid}"
        else if declared == [ ] then
          throw "${recipe}: `[package.metadata.np] targets` in ${manifest.path} is empty, so ${noun} would release nothing: list one or more of ${valid}, or remove it to release every target"
        else
          declared;
      unknown = builtins.filter (name: !(builtins.elem name known)) (
        if chosen == null then [ ] else chosen
      );
    in
    if unknown != [ ] then
      throw "${recipe}: unknown release target: ${builtins.concatStringsSep ", " unknown}; the targets are ${valid}"
    else if chosen == null then
      offered
    else
      lib.getAttrs (builtins.filter (name: offered ? ${name}) chosen) offered;

  # The shell function `place <path> <source>` that copies a declared file
  # to `<base>/<path>`: copies dereference links and keep the executable
  # bit; a path already written is refused, as is a path under a file.
  placeFunction =
    {
      recipe,
      target,
      base,
    }:
    ''
      place() {
        dest="${base}/$1"
        if [ -e "$dest" ] || [ -L "$dest" ]; then
          echo "${recipe}: ${target} \"$1\" is a path the build already wrote" >&2
          exit 1
        fi
        parent=''${dest%/*}
        while [ "$parent" != "${base}" ]; do
          if [ -e "$parent" ] && [ ! -d "$parent" ]; then
            echo "${recipe}: ${target} \"$1\" lies under the file ''${parent#"${base}/"}" >&2
            exit 1
          fi
          parent=''${parent%/*}
        done
        mkdir -p "''${dest%/*}"
        cp -RL "$2" "$dest"
        chmod -R u+w "$dest"
      }

    '';

  # `files` checked at evaluation, for every target it names: each name one
  # of `known`, each entry a source (a path, a string or a derivation) at
  # a relative path with no empty, `.` or `..` component, and on, under or
  # above no other declared path of that target nor one forge writes there
  # (`owned target`). It returns `true`, or stops evaluation naming what is
  # wrong.
  checkFiles =
    {
      lib,
      files,
      owned,
      where,
      known ? knownTargets,
    }:
    let
      unknown = builtins.filter (name: !(builtins.elem name known)) (builtins.attrNames files);
      # `a` is `b`, lies under it, or lies above it.
      overlaps = a: b: a == b || lib.hasPrefix "${b}/" a || lib.hasPrefix "${a}/" b;
      checkEntry =
        target: path: source:
        let
          at = "${where}: ${target} \"${path}\"";
        in
        if badPath lib path then
          throw "${at}: the path must be relative, with no empty, `.` or `..` component"
        else if !(builtins.isPath source || builtins.isString source || lib.isDerivation source) then
          throw "${at}: an entry is its source: a path, a string or a derivation"
        else
          true;
      checkTarget =
        target: entries:
        let
          paths = builtins.attrNames entries;
          ownedClashes = builtins.concatMap (
            path:
            map (own: "\"${path}\" and forge's \"${own}\"") (builtins.filter (overlaps path) (owned target))
          ) paths;
          # Each pair once: a path against the paths after it.
          declaredClashes = builtins.concatLists (
            lib.imap0 (
              i: path:
              map (other: "\"${path}\" and \"${other}\"") (
                builtins.filter (overlaps path) (lib.drop (i + 1) paths)
              )
            ) paths
          );
          clashes = ownedClashes ++ declaredClashes;
        in
        if !builtins.isAttrs entries then
          throw "${where}: ${target} must be an attribute set of archive paths"
        else if !builtins.all (path: checkEntry target path entries.${path}) paths then
          false
        else if clashes != [ ] then
          throw "${where}: ${target}: ${builtins.concatStringsSep "; " clashes}: a declared path may not lie on, under or above another declared path or one forge writes"
        else
          true;
    in
    if !builtins.isAttrs files then
      throw "${where}: must be an attribute set keyed by release target"
    else if unknown != [ ] then
      throw "${where}: unknown release target ${builtins.concatStringsSep ", " unknown}; the targets are ${builtins.concatStringsSep ", " known}"
    else
      builtins.all (target: checkTarget target files.${target}) (builtins.attrNames files);

  # What every recipe takes from this file.
  helpers = {
    inherit
      crateManifest
      pieceArgs
      portableDarwin
      knownTargets
      nativeTargets
      isDesktop
      engineOf
      desktopRecipe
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
      normalisedLock =
        lockSrc:
        let
          blocks = pkgs.lib.splitString "\n[[package]]\n" (builtins.readFile (lockSrc + "/Cargo.lock"));
          member = block: !(pkgs.lib.hasInfix "\nsource = " ("\n" + block));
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
      # builds on: the build's inputs, and the libraries a window process
      # opens by name, whose directories are its run path. On macOS
      # nixpkgs' default SDK links either toolkit and the default linker
      # suffices, so nothing is added. On Linux the build finds the window
      # libraries through pkg-config; a gpui window opens Wayland, the
      # Vulkan loader and libglvnd by name, a Bevy window Bevy's own list
      # (its Nix instructions: the Vulkan loader, X11, xkbcommon, Wayland
      # and ALSA with its plugins). A window people run reads the host's GPU
      # drivers and nixpkgs' Mesa, lavapipe the fallback; tests read
      # lavapipe alone.
      #
      # The run path is linked into the binaries (DT_RUNPATH), as nixpkgs
      # does for programs that `dlopen` their libraries, and never put on
      # `LD_LIBRARY_PATH`: a library path is inherited by every child, so a
      # host program a window process or a test starts (xauth, xdotool,
      # aplay) would load these libraries, built against Nix's glibc, and
      # fail. A `dlopen` by name searches the calling object's RUNPATH, and
      # cargo links the same flags into the executable and into any dylib
      # (`bevy/dynamic_linking`), so either finds them.
      windowPlatform =
        let
          none = {
            nativeBuildInputs = [ ];
            buildInputs = [ ];
            libraries = [ ];
          };
          # Mesa's lavapipe manifest, the CPU's Vulkan driver.
          lavapipe = "${pkgs.mesa}/share/vulkan/icd.d/lvp_icd.${pkgs.stdenv.hostPlatform.parsed.cpu.name}.json";
          # Every Vulkan driver manifest of nixpkgs' Mesa but PowerVR's, the
          # one whose device enumeration fails, and logs a loader error, on
          # a machine without its device. Lavapipe must be among them.
          mesaVulkanDrivers = pkgs.runCommandLocal "mesa-vulkan-drivers" { } ''
            mkdir -p "$out"
            for manifest in ${pkgs.mesa}/share/vulkan/icd.d/*.json; do
              case "''${manifest##*/}" in
                powervr_mesa_icd.*) ;;
                *) ln -s "$manifest" "$out/" ;;
              esac
            done
            test -e "$out/${baseNameOf lavapipe}"
          '';
        in
        {
          aarch64-darwin = {
            engines = {
              gpui = none;
              bevy = none;
            };
            runEnvironment = _libraries: { };
            testEnvironment = _libraries: { };
            runPath = _libraries: "";
            linkRunPath = _libraries: [ ];
          };
          x86_64-linux = {
            engines = {
              gpui = {
                nativeBuildInputs = [ pkgs.pkg-config ];
                buildInputs = [
                  pkgs.libxkbcommon
                  pkgs.libxcb
                  pkgs.fontconfig
                ];
                libraries = [
                  pkgs.wayland
                  pkgs.vulkan-loader
                  pkgs.libglvnd
                ];
              };
              bevy = {
                nativeBuildInputs = [ pkgs.pkg-config ];
                buildInputs = [
                  pkgs.alsa-lib
                  pkgs.udev
                  pkgs.wayland
                  pkgs.libxkbcommon
                ];
                libraries = [
                  pkgs.vulkan-loader
                  pkgs.libx11
                  pkgs.libxcursor
                  pkgs.libxi
                  pkgs.libxrandr
                  pkgs.libxkbcommon
                  pkgs.wayland
                  pkgs.alsa-lib-with-plugins
                ];
              };
            };
            # A window people run (`np up`, `cargo run`) offers the loader
            # nixpkgs' Mesa drivers and the host's (NixOS's
            # `/run/opengl-driver`, such as NVIDIA's), so it draws on the
            # host's GPU, and on Mesa's lavapipe, the CPU, where there is
            # none. PowerVR's is left out: on a machine without its device
            # it logs loader errors.
            #
            # Tests read lavapipe's manifest alone, as nixpkgs'
            # `mesa.llvmpipeHook` names it, so a test that draws runs the same
            # driver on every host, GPU or not, and the loader tries no other.
            #
            # The loader takes its driver list only from the environment or
            # from paths every Vulkan program reads, so unlike the run path
            # either value also reaches the programs a window process or a
            # test starts: a host Vulkan program among them would load the
            # store's drivers.
            runEnvironment = _libraries: {
              VK_DRIVER_FILES = "${mesaVulkanDrivers}:/run/opengl-driver/share/vulkan/icd.d";
            };
            testEnvironment = _libraries: {
              VK_DRIVER_FILES = lavapipe;
            };
            runPath = pkgs.lib.makeLibraryPath;
            # A setup hook for the dev shell: every binary cargo links there
            # for the host target, tests and dylibs included, gets the run
            # path. `CARGO_TARGET_<triple>_RUSTFLAGS`, as nixpkgs'
            # `libcosmicAppHook` sets for the same libraries, so a
            # `wasm32-unknown-unknown` build is left alone and cargo relinks
            # when the run path changes.
            linkRunPath = libraries: [
              (pkgs.makeSetupHook {
                name = "window-run-path-hook";
                substitutions = {
                  cargoTarget = pkgs.stdenv.hostPlatform.rust.cargoEnvVarTarget;
                  runPath = pkgs.lib.makeLibraryPath libraries;
                };
              } ./window-run-path.sh)
            ];
          };
        }
        .${system}
          or (throw "forge rust.workspace: a desktop app builds on aarch64-darwin and x86_64-linux, so `window.devInputs`, `window.runEnvironment`, `window.testEnvironment` and `window.engines` have nothing for ${system}");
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
      # The `wasm-bindgen` CLI a web build runs (a Bevy app's, or a gpui
      # app's that declares one): the version the workspace's `Cargo.lock`
      # locks, from the project's own nixpkgs
      # (`wasm-bindgen-cli_<major>_<minor>_<patch>`), since the CLI must
      # equal the crate exactly. When it cannot be had, a stand-in of the
      # same name that prints why and exits 1, so the dev shell still
      # evaluates and only the web build fails.
      wasmBindgen =
        let
          lockPath = root + "/Cargo.lock";
          locked =
            if builtins.pathExists lockPath then
              pkgs.lib.unique (
                map (package: package.version) (
                  builtins.filter (package: (package.name or null) == "wasm-bindgen") (
                    (builtins.fromTOML (builtins.readFile lockPath)).package or [ ]
                  )
                )
              )
            else
              null;
          # A nixpkgs attribute that exists and evaluates: a removed
          # version can remain as an alias that throws.
          packaged = name: pkgs ? ${name} && (builtins.tryEval pkgs.${name}).success;
          attribute = version: "wasm-bindgen-cli_" + builtins.replaceStrings [ "." ] [ "_" ] version;
          newest = pkgs.lib.optionalString (packaged "wasm-bindgen-cli") " (its newest is ${pkgs.wasm-bindgen-cli.version})";
          # Its message is also `passthru.refusal`, which `rust.bevy` gives
          # as the release's refusal; passthru leaves the derivation as it was.
          standIn =
            message:
            (pkgs.writeShellScriptBin "wasm-bindgen" ''
              printf '%s\n' ${pkgs.lib.escapeShellArg message} >&2
              exit 1
            '').overrideAttrs
              (previous: {
                passthru = (previous.passthru or { }) // {
                  refusal = message;
                };
              });
          version = builtins.head locked;
        in
        if locked == null then
          standIn "Cargo.lock does not exist yet, so forge cannot tell which wasm-bindgen the web build needs: build once to write it, then re-enter the dev shell."
        else if locked == [ ] then
          standIn "Cargo.lock locks no wasm-bindgen, so forge cannot tell which wasm-bindgen CLI the web build needs: a web build needs the wasm-bindgen crate, which Bevy, and gpui's web platform, bring for wasm32-unknown-unknown. Check that Cargo.lock is the workspace's current one, then re-enter the dev shell."
        else if builtins.length locked > 1 then
          standIn "Cargo.lock locks several wasm-bindgen versions (${builtins.concatStringsSep ", " locked}), so forge cannot tell which CLI the web build needs, and the CLI must equal the crate exactly. Bring the lock to one version (`cargo tree --invert wasm-bindgen` shows what pulls in each), then re-enter the dev shell."
        else if packaged (attribute version) then
          pkgs.${attribute version}
        else
          standIn "wasm-bindgen ${version} is what Cargo.lock locks, and this project's nixpkgs does not package that version${newest}. The web build needs the CLI to equal the crate exactly. Update nixpkgs to one that packages ${version} (`np nix flake update nixpkgs`), or move Cargo.lock to a packaged version.";
      # The cross targets import the nixpkgs `pkgs` comes from, as np's
      # fragments import the project's `nixpkgs` input.
      windowsPkgs = import pkgs.path {
        localSystem = system;
        crossSystem = {
          config = "x86_64-w64-mingw32";
          libc = "msvcrt";
        };
      };
      windows-toolchain = fenixPkgs.combine [
        (fenixPkgs.stable.withComponents buildComponents)
        fenixPkgs.targets."x86_64-pc-windows-gnu".stable.rust-std
      ];
      muslPkgs = import pkgs.path {
        localSystem = system;
        crossSystem = {
          config = "x86_64-unknown-linux-musl";
          isStatic = true;
        };
      };
      musl-toolchain = fenixPkgs.combine [
        (fenixPkgs.stable.withComponents buildComponents)
        fenixPkgs.targets."x86_64-unknown-linux-musl".stable.rust-std
      ];
      # A web build, a Bevy app's or a gpui app's: the build toolchain with
      # the `wasm32-unknown-unknown` std, and the same nixpkgs.
      wasm-toolchain = fenixPkgs.combine [
        (fenixPkgs.stable.withComponents buildComponents)
        fenixPkgs.targets."wasm32-unknown-unknown".stable.rust-std
      ];
      # Same nixpkgs as the host: Apple Silicon cross-compiles to Intel Mac
      # with the rust-std target, not a second pkgs.
      appleX86-toolchain = fenixPkgs.combine [
        (fenixPkgs.stable.withComponents buildComponents)
        fenixPkgs.targets."x86_64-apple-darwin".stable.rust-std
      ];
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
        # Each engine's own set, whatever the workspace holds: `rust.desktop`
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
  inherit (import ./desktop helpers) desktop bevy;
  backend = import ./backend.nix helpers;
  library = import ./library.nix helpers;
}
