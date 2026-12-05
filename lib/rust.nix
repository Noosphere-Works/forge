# The Rust recipes: a Cargo workspace built with crane and a fenix toolchain,
# and each crate's piece. np's `rust/` and `piece/rust-*.nix` flake fragments,
# with the crate's name as an argument.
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

  # The kinds a CLI generates with its hidden `--generate <kind>`, named in
  # its `[package.metadata.np] generate`, each with its path in the prefix:
  # where nixpkgs' `installShellFiles` installs a man page and completions.
  generatedPaths = crate: {
    man = "share/man/man1/${crate}.1";
    complete-bash = "share/bash-completion/completions/${crate}.bash";
    complete-zsh = "share/zsh/site-functions/_${crate}";
    complete-fish = "share/fish/vendor_completions.d/${crate}.fish";
    complete-powershell = "share/powershell/${crate}.ps1";
    complete-elvish = "share/elvish/lib/${crate}.elv";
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

  # `files` checked at evaluation, for every target it names: each name a
  # known target, each entry a source (a path, a string or a derivation) at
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
    }:
    let
      unknown = builtins.filter (name: !(builtins.elem name knownTargets)) (builtins.attrNames files);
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
      throw "${where}: unknown release target ${builtins.concatStringsSep ", " unknown}; the targets are ${builtins.concatStringsSep ", " knownTargets}"
    else
      builtins.all (target: checkTarget target files.${target}) (builtins.attrNames files);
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
      toolchain = fenixPkgs.combine [
        (fenixPkgs.stable.withComponents [
          "cargo"
          "clippy"
          "rust-analyzer"
          "rust-src"
          "rustc"
        ])
        fenixPkgs.complete.rustfmt
      ];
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
      desktopMembers = map (toml: toml.package.name) (
        builtins.filter (toml: (toml.package.metadata.np or { }) ? desktop) memberManifests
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
      # What a desktop app's window needs, on each system it builds on. On
      # macOS nixpkgs' default SDK links the toolkit and the default linker
      # suffices, so nothing is added. On Linux the build finds the window
      # libraries through pkg-config, and a window process opens Wayland,
      # the Vulkan loader and libglvnd by name; the loader reads only
      # nixpkgs' Mesa drivers and NixOS's system drivers, never a host's.
      windowInputs =
        {
          aarch64-darwin = {
            nativeBuildInputs = [ ];
            buildInputs = [ ];
            runEnvironment = { };
          };
          x86_64-linux = {
            nativeBuildInputs = [ pkgs.pkg-config ];
            buildInputs = [
              pkgs.libxkbcommon
              pkgs.libxcb
              pkgs.fontconfig
            ];
            runEnvironment = {
              LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath [
                pkgs.wayland
                pkgs.vulkan-loader
                pkgs.libglvnd
              ];
              VK_DRIVER_FILES = "${pkgs.mesa}/share/vulkan/icd.d:/run/opengl-driver/share/vulkan/icd.d";
            };
          };
        }
        .${system}
          or (throw "forge rust.workspace: a desktop app builds on aarch64-darwin and x86_64-linux, so `window.devInputs` and `window.runEnvironment` have nothing for ${system}");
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
      # shell to take: `inputsFrom = [ window.devInputs ]`, and
      # `window.runEnvironment` given to window processes alone.
      window = {
        members = desktopMembers;
        # A shell used only to carry the inputs: never entered or built.
        devInputs = pkgs.mkShell {
          name = "window-inputs";
          inherit (windowInputs) nativeBuildInputs buildInputs;
        };
        inherit (windowInputs) runEnvironment;
      };
    };

  # A command-line crate: its build, and the portable binaries it ships
  # on this build system, each assembled as an install prefix. `targets` is
  # the piece's set; without it, the crate's own `[package.metadata.np]
  # targets` in its `Cargo.toml`; with neither, every archive this system
  # offers. `files` adds declared files to each prefix, keyed by target and
  # then by path in the prefix. A crate
  # whose manifest lists `[package.metadata.np] generate` kinds ships, in
  # every prefix, what its native build prints for `--generate <kind>`. A
  # crate with `[package.metadata.np.desktop]` is refused.
  cli =
    {
      workspace,
      crate,
      targets ? null,
      files ? { },
    }:
    let
      inherit (workspace)
        pkgs
        system
        craneLib
        windows
        musl
        appleX86
        ;
      inherit (pkgs) lib;
      manifest = crateManifest workspace crate;
      args = pieceArgs workspace crate manifest;
      # The cross targets build the crate's own dependencies, so no other
      # crate's dependencies need to cross, with the versions normalised as for
      # the workspace.
      crossArgs = target: {
        inherit (args) pname version cargoExtraArgs;
        cargoArtifacts = workspace.dependenciesOf target.craneLib (
          target.commonArgs // { inherit (args) cargoExtraArgs; }
        );
      };
      # A Darwin binary that runs without Nix: macOS's libiconv, then re-signed.
      darwinArgs =
        build:
        build
        // portableDarwin {
          inherit pkgs;
          binaries = [ "bin/${crate}" ];
        };
      offered =
        if system == "x86_64-linux" then
          {
            linux-x86_64 = musl.craneLib.buildPackage (musl.commonArgs // crossArgs musl);
            windows-x86_64 = windows.craneLib.buildPackage (windows.commonArgs // crossArgs windows);
          }
        else if system == "aarch64-darwin" then
          {
            darwin-aarch64 = craneLib.buildPackage (darwinArgs args);
            darwin-x86_64 = appleX86.craneLib.buildPackage (
              darwinArgs (appleX86.commonArgs // crossArgs appleX86)
            );
          }
        else
          { };
      valid = builtins.concatStringsSep ", " knownTargets;
      declared = manifest.toml.package.metadata.np.targets or null;
      # The argument wins over the manifest's declaration.
      chosen =
        if targets != null then
          targets
        else if declared == null then
          null
        else if !(builtins.isList declared && builtins.all builtins.isString declared) then
          throw "forge rust.cli: `[package.metadata.np] targets` in ${manifest.path} must be a list of target names from: ${valid}"
        else if declared == [ ] then
          throw "forge rust.cli: `[package.metadata.np] targets` in ${manifest.path} is empty, so the CLI would release nothing: list one or more of ${valid}, or remove it to release every target"
        else
          declared;
      unknown = builtins.filter (name: !(builtins.elem name knownTargets)) (
        if chosen == null then [ ] else chosen
      );
      selected =
        if unknown != [ ] then
          throw "forge rust.cli: unknown release target: ${builtins.concatStringsSep ", " unknown}"
        else if chosen == null then
          offered
        else
          lib.getAttrs (builtins.filter (name: offered ? ${name}) chosen) offered;

      # The crate built for the build system, as `package` ships it.
      nativeBuild = craneLib.buildPackage args;

      # `[package.metadata.np] generate`: the kinds the CLI answers with its
      # hidden `--generate <kind>`, or none without the key.
      kinds = builtins.attrNames (generatedPaths crate);
      validKinds = builtins.concatStringsSep ", " kinds;
      wanted = manifest.toml.package.metadata.np.generate or null;
      generateWhere = "forge rust.cli: `[package.metadata.np] generate` in ${manifest.path}";
      generate =
        if wanted == null then
          [ ]
        else if !(builtins.isList wanted && builtins.all builtins.isString wanted) then
          throw "${generateWhere} must be a list of kinds from: ${validKinds}"
        else if wanted == [ ] then
          throw "${generateWhere} is empty: list one or more of ${validKinds}, or remove it to ship no man page or completions"
        else
          let
            unknownKinds = builtins.filter (kind: !(builtins.elem kind kinds)) wanted;
            repeated = builtins.filter (
              kind: builtins.length (builtins.filter (other: other == kind) wanted) > 1
            ) (lib.unique wanted);
          in
          if unknownKinds != [ ] then
            throw "${generateWhere}: unknown kind ${builtins.concatStringsSep ", " unknownKinds}; the kinds are ${validKinds}"
          else if repeated != [ ] then
            throw "${generateWhere} lists ${builtins.concatStringsSep ", " repeated} more than once"
          else
            wanted;
      # Each kind's text, from the native build once for every prefix: it
      # depends on the clap definition, not the target, so no target binary
      # runs. A kind whose run exits non-zero or prints nothing fails the
      # build; every such kind is named.
      generated = pkgs.runCommand "${crate}-generated-${args.version}" { } (
        ''
          run() {
            dest=$out/$2
            mkdir -p "''${dest%/*}"
            if HOME=$TMPDIR ${nativeBuild}/bin/${crate} --generate "$1" > "$dest"; then
              [ -s "$dest" ] || echo "  $1: printed nothing" >> "$TMPDIR/failed"
            else
              echo "  $1: exited with status $?" >> "$TMPDIR/failed"
            fi
          }

        ''
        + lib.concatMapStrings (kind: ''
          run ${kind} ${lib.escapeShellArg (generatedPaths crate).${kind}}
        '') generate
        + ''
          if [ -s "$TMPDIR/failed" ]; then
            echo "forge rust.cli: ${crate} --generate <kind> must print the text and exit 0 for each kind ${manifest.path} lists under [package.metadata.np] generate:" >&2
            cat "$TMPDIR/failed" >&2
            exit 1
          fi
        ''
      );

      # The build system's own target: `package` takes its files.
      native = nativeTargets.${system} or null;
      where = "forge rust.cli: `files` for ${crate}";
      # The paths forge writes in a target's prefix.
      owned =
        target:
        [
          (if target == "windows-x86_64" then "bin/${crate}.exe" else "bin/${crate}")
        ]
        ++ map (kind: (generatedPaths crate).${kind}) generate;
      # `files`, once every target this system builds has a key and every
      # entry passes `checkFiles`. `{ }` declares nothing for any target.
      missing = builtins.filter (target: !(files ? ${target})) (
        lib.unique (builtins.attrNames selected ++ lib.optional (native != null) native)
      );
      checkedFiles =
        if files == { } then
          files
        else if !builtins.isAttrs files then
          throw "${where}: must be an attribute set keyed by release target"
        else if missing != [ ] then
          throw "${where}: no key for ${builtins.concatStringsSep ", " missing}, which ${system} builds; give `{ }` for a target with nothing extra"
        else if
          checkFiles {
            inherit lib files owned;
            inherit where;
          }
        then
          files
        else
          files;

      # A prefix: `build`'s `bin/`, the generated files, then each declared
      # file at its path. A `runCommand` has no fixup phase, so nothing is
      # stripped or rewritten. Copies dereference links and keep the
      # executable bit; a path the build already wrote is refused, as are
      # paths under a file.
      assemble =
        target: build:
        let
          entries = checkedFiles.${target} or { };
        in
        pkgs.runCommand "${crate}-${args.version}"
          {
            passthru = {
              binary = build;
              inherit (args) version;
              # The generated files alone, or null without `generate`.
              generated = if generate == [ ] then null else generated;
            };
            meta.mainProgram = crate;
          }
          (
            ''
              place() {
                dest="$out/$1"
                if [ -e "$dest" ] || [ -L "$dest" ]; then
                  echo "forge rust.cli: ${target} \"$1\" is a path the build already wrote" >&2
                  exit 1
                fi
                parent=''${dest%/*}
                while [ "$parent" != "$out" ]; do
                  if [ -e "$parent" ] && [ ! -d "$parent" ]; then
                    echo "forge rust.cli: ${target} \"$1\" lies under the file ''${parent#"$out/"}" >&2
                    exit 1
                  fi
                  parent=''${parent%/*}
                done
                mkdir -p "''${dest%/*}"
                cp -RL "$2" "$dest"
                chmod -R u+w "$dest"
              }

              mkdir -p $out
              cp -RL ${build}/bin $out/bin
            ''
            + lib.optionalString (generate != [ ]) ''
              cp -RL ${generated}/. $out/
            ''
            + ''
              chmod -R u+w $out
            ''
            + lib.concatMapStrings (path: ''
              place ${lib.escapeShellArg path} ${lib.escapeShellArg "${entries.${path}}"}
            '') (builtins.attrNames entries)
          );
    in
    # A crate with the desktop key is a desktop app, whichever recipe its
    # flake names: np reads the same key, so a CLI recipe for it means np
    # and forge disagree on its kind.
    if (manifest.toml.package.metadata.np or { }) ? desktop then
      throw "forge rust.cli: ${manifest.path} has `[package.metadata.np.desktop]`, so ${crate} is a desktop app, not a CLI: build it with `rust.desktop`, as np does for a crate with that key"
    else
      {
        package =
          if native == null && files != { } then
            throw "${where}: ${system} has no release target of its own, so `package` cannot take declared files"
          else
            assemble (if native == null then system else native) nativeBuild;
        release.targets = builtins.seq checkedFiles (
          builtins.seq generate (builtins.mapAttrs assemble selected)
        );
      };

  # A server crate: built, released by no target.
  backend =
    { workspace, crate }:
    {
      package = workspace.craneLib.buildPackage (
        pieceArgs workspace crate (crateManifest workspace crate)
      );
    };

  # A library crate: built, with nothing to install or release.
  library =
    { workspace, crate }:
    {
      package = workspace.craneLib.buildPackage (
        pieceArgs workspace crate (crateManifest workspace crate)
        // {
          # A library has nothing to install: the build compiles it and leaves
          # `$out` empty.
          installPhaseCommand = "mkdir -p $out";
        }
      );
    };
}
