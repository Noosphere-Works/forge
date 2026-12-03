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
      cargoTestExtraArgs = "--package ${crate}";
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

  # Each release target's Rust triple, whose dependencies its notices list.
  targetTriples = {
    darwin-aarch64 = "aarch64-apple-darwin";
    darwin-x86_64 = "x86_64-apple-darwin";
    linux-x86_64 = "x86_64-unknown-linux-musl";
    windows-x86_64 = "x86_64-pc-windows-gnu";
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

  # A file name the notices take as a licence text, ignoring case.
  licenceName =
    lib: name:
    builtins.match "(licen[cs]e|copying|copyright|notice|unlicense).*" (lib.toLower name) != null;

  # The workspace's `[workspace.metadata.np.license-texts]` in its root
  # `Cargo.toml`: crate name to the files, relative to the workspace root,
  # whose text stands for that crate's when a version of it ships none. Each
  # value becomes a list of paths; a bad shape or a path that is not a file
  # stops evaluation, naming it.
  licenseTextsOf =
    lib: workspace:
    let
      table =
        (builtins.fromTOML (builtins.readFile (workspace.root + "/Cargo.toml")))
        .workspace.metadata.np.license-texts or { };
      where = "forge rust.cli: `[workspace.metadata.np.license-texts]` in Cargo.toml";
      checkPath =
        name: path:
        let
          file = workspace.root + "/${path}";
        in
        if !builtins.isString path then
          throw "${where}: ${name} must list paths as strings"
        else if lib.hasPrefix "/" path || badPath lib path then
          throw "${where}: ${name}: \"${path}\" must be relative to the workspace root, with no empty, `.` or `..` component"
        else if !builtins.pathExists file then
          throw "${where}: ${name}: \"${path}\" does not exist"
        else if builtins.readFileType file != "regular" then
          throw "${where}: ${name}: \"${path}\" is not a file"
        else
          file;
    in
    if !builtins.isAttrs table then
      throw "${where} must be a table of crate names to lists of paths"
    else
      builtins.mapAttrs (
        name: paths:
        if !builtins.isList paths || paths == [ ] then
          throw "${where}: ${name} must be a non-empty list of paths"
        else
          map (checkPath name) paths
      ) table;

  # The licence notices of `crate` in the Cargo workspace `src`, built for
  # `triple`: `THIRD-PARTY-NOTICES` for every third-party package the crate
  # reaches by normal and build edges on that target, the crate's own licence
  # files, and `toolchain/` with the notices of the Rust standard library and
  # of the C runtime the target links statically. `licenseTexts` maps a crate
  # name to the files that stand for its text when a version of it ships
  # none. It runs `cargo metadata` on the vendored sources and compiles
  # nothing. A package with no text, a stale or contradicted `licenseTexts`
  # entry, or a missing toolchain file fails the build.
  notices =
    {
      craneLib,
      src,
      crate,
      triple,
      licenseTexts ? { },
    }:
    let
      pkgs = craneLib.callPackage ({ pkgs }: pkgs) { };
      inherit (pkgs) lib;
      texts = pkgs.writeText "license-texts.json" (
        builtins.toJSON (builtins.mapAttrs (_: map (path: "${path}")) licenseTexts)
      );
      # musl's and mingw-w64's source as nixpkgs builds them; the mingw-w64
      # runtime, its import libraries and winpthreads come from one tarball.
      musl = pkgs.musl;
      mingw = pkgs.windows.mingw_w64_headers;
      extract = source: member: dest: ''
        mkdir -p "$out/toolchain/${dirOf dest}"
        tar -xOf ${source} ${lib.escapeShellArg member} > "$out/toolchain/${dest}"
        [ -s "$out/toolchain/${dest}" ] || { echo "forge notices: ${member} is empty in ${source}" >&2; exit 1; }
      '';
      toolchain =
        lib.optionalString (lib.hasSuffix "-linux-musl" triple) (
          extract musl.src "musl-${musl.version}/COPYRIGHT" "musl/COPYRIGHT"
        )
        + lib.optionalString (lib.hasSuffix "-windows-gnu" triple) (
          extract mingw.src
            "mingw-w64-v${mingw.version}/COPYING.MinGW-w64-runtime/COPYING.MinGW-w64-runtime.txt"
            "mingw-w64/COPYING.MinGW-w64-runtime.txt"
          +
            extract mingw.src "mingw-w64-v${mingw.version}/mingw-w64-libraries/winpthreads/COPYING"
              "mingw-w64/winpthreads-COPYING"
        );
    in
    craneLib.mkCargoDerivation {
      inherit src;
      pname = "${crate}-notices";
      version = triple;
      strictDeps = true;
      cargoArtifacts = null;
      doInstallCargoArtifacts = false;
      # The texts are copied verbatim: no fixup touches them.
      dontFixup = true;
      cargoVendorDir = craneLib.vendorCargoDeps { inherit src; };
      nativeBuildInputs = [ pkgs.buildPackages.python3 ];
      buildPhaseCargoCommand = ''
        cargo metadata --format-version 1 --locked --offline --filter-platform ${triple} > "$TMPDIR/filtered.json"
        cargo metadata --format-version 1 --locked --offline > "$TMPDIR/all.json"
      '';
      installPhaseCommand = ''
        python3 ${./rust/notices.py} \
          --metadata "$TMPDIR/filtered.json" \
          --all-metadata "$TMPDIR/all.json" \
          --crate ${lib.escapeShellArg crate} \
          --triple ${triple} \
          --license-texts ${texts} \
          --out "$out"
        rustStd=${craneLib.rustc}/share/doc/rust/COPYRIGHT-library.html
        [ -s "$rustStd" ] || { echo "forge notices: the toolchain has no $rustStd" >&2; exit 1; }
        mkdir -p "$out/toolchain/rust"
        cp "$rustStd" "$out/toolchain/rust/COPYRIGHT-library.html"
      ''
      + toolchain;
    };

  # `files` checked at evaluation, for every target it names: each name a
  # known target, each entry `{ source; notices; }` with `notices` a list, at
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
        target: path: entry:
        let
          at = "${where}: ${target} \"${path}\"";
          extra = builtins.attrNames (
            builtins.removeAttrs entry [
              "source"
              "notices"
            ]
          );
        in
        if badPath lib path then
          throw "${at}: the path must be relative, with no empty, `.` or `..` component"
        else if !builtins.isAttrs entry then
          throw "${at}: an entry is `{ source; notices; }`"
        else if extra != [ ] then
          throw "${at}: unknown attribute ${builtins.concatStringsSep ", " extra}; an entry is `{ source; notices; }`"
        else if !(entry ? source) then
          throw "${at}: has no `source`"
        else if !(entry ? notices) then
          throw "${at}: has no `notices`: list the files whose text covers it, or `[ ]` when it is under the CLI's own licence"
        else if !builtins.isList entry.notices then
          throw "${at}: `notices` must be a list of files"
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
  inherit portableDarwin notices;

  # The Cargo workspace at `root`, its crates under `crateDir`, built for
  # `system` with `pkgs`.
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
        "clippy"
        "rustc"
        "rust-std"
      ];
      buildToolchain = fenixPkgs.stable.withComponents buildComponents;
      craneLib = (inputs.crane.mkLib pkgs).overrideToolchain buildToolchain;
      # `cargo fmt` reads the project's nightly rustfmt options.
      fmtCraneLib = (inputs.crane.mkLib pkgs).overrideToolchain toolchain;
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
        # Packages build without running the tests; `checks.test` runs them.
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
      cargoArtifacts = dependenciesOf craneLib (
        commonArgs
        // {
          # The dependencies build for the tests too, so the checks reuse them.
          doCheck = true;
        }
      );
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
        fmtCraneLib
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
        commonArgs
        // {
          inherit cargoArtifacts;
        }
      );
    };

  # A command-line crate: its build, and the portable binaries it ships
  # on this build system, each assembled as an install prefix. `targets` is
  # the piece's set; without it, the crate's own `[package.metadata.np]
  # targets` in its `Cargo.toml`; with neither, every archive this system
  # offers. `files` adds declared files to each prefix, keyed by target and
  # then by path in the prefix. Each prefix holds the crate's licence
  # notices for its target in `share/licenses/<crate>/`; `release.notices`
  # are those of every selected target, buildable on any system. A crate
  # whose manifest lists `[package.metadata.np] generate` kinds ships, in
  # every prefix, what its native build prints for `--generate <kind>`.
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

      # The licence notices, built on this system for any triple: they need
      # only `cargo metadata` and the vendored sources. The source keeps the
      # licence files the workspace filter leaves out, and the crate's own
      # `license-file`.
      rootToml = builtins.fromTOML (builtins.readFile (workspace.root + "/Cargo.toml"));
      licenseFile = manifest.toml.package.license-file or null;
      ownFile =
        if builtins.isString licenseFile then
          [ (toString (workspace.root + "/${dirOf manifest.path}/${licenseFile}")) ]
        else if licenseFile == { workspace = true; } && rootToml ? workspace.package.license-file then
          [ (toString (workspace.root + "/${rootToml.workspace.package.license-file}")) ]
        else
          [ ];
      noticesSrc = lib.cleanSourceWith {
        name = "source";
        src = lib.cleanSource workspace.root;
        filter =
          path: type:
          workspace.sourceFilter path type || licenceName lib (baseNameOf path) || builtins.elem path ownFile;
      };
      licenseTexts = licenseTextsOf lib workspace;
      noticesFor =
        triple:
        notices {
          inherit (workspace) craneLib;
          src = noticesSrc;
          inherit crate triple licenseTexts;
        };
      # Every selected target's, on every system.
      releaseNotices = lib.genAttrs (
        if unknown != [ ] then
          throw "forge rust.cli: unknown release target: ${builtins.concatStringsSep ", " unknown}"
        else if chosen == null then
          knownTargets
        else
          lib.unique chosen
      ) (target: noticesFor targetTriples.${target});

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
          "share/licenses/${crate}"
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

      # A prefix: `build`'s `bin/`, `noticesOf` in `share/licenses/<crate>/`,
      # the generated files, then each declared file at its path, its notices appended to
      # `THIRD-PARTY-NOTICES` under its path. A `runCommand` has no fixup
      # phase, so nothing is stripped or rewritten. Copies dereference links
      # and keep the executable bit; a path the build already wrote is
      # refused, as are paths under a file.
      assemble =
        noticesOf: target: build:
        let
          entries = checkedFiles.${target} or { };
          licences = "$out/share/licenses/${crate}";
          rule = lib.fixedWidthString 75 "-" "";
          declaredNotices =
            lib.optionalString (entries != { }) ''
              printf '\nDeclared files\n==============\n' >> "${licences}/THIRD-PARTY-NOTICES"
            ''
            + lib.concatMapStrings (
              path:
              let
                files = entries.${path}.notices;
              in
              ''
                printf '\n%s\n%s\n%s\n\n' ${rule} ${lib.escapeShellArg path} ${rule} >> "${licences}/THIRD-PARTY-NOTICES"
              ''
              + (
                if files == [ ] then
                  ''
                    printf '%s\n' ${lib.escapeShellArg "Under ${crate}'s own licence."} >> "${licences}/THIRD-PARTY-NOTICES"
                  ''
                else
                  lib.concatMapStrings (file: ''
                    notice ${lib.escapeShellArg "${file}"}
                  '') files
              )
            ) (builtins.attrNames entries);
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

              # A notice's text, ended by a newline.
              notice() {
                cat "$1" >> "${licences}/THIRD-PARTY-NOTICES"
                [ -z "$(tail -c 1 "$1")" ] || echo >> "${licences}/THIRD-PARTY-NOTICES"
              }

              mkdir -p $out
              cp -RL ${build}/bin $out/bin
              mkdir -p $out/share/licenses
              cp -RL ${noticesOf} ${licences}
            ''
            + lib.optionalString (generate != [ ]) ''
              cp -RL ${generated}/. $out/
            ''
            + ''
              chmod -R u+w $out
            ''
            + lib.concatMapStrings (path: ''
              place ${lib.escapeShellArg path} ${lib.escapeShellArg "${entries.${path}.source}"}
            '') (builtins.attrNames entries)
            + declaredNotices
          );
    in
    {
      package =
        if native == null && files != { } then
          throw "${where}: ${system} has no release target of its own, so `package` cannot take declared files"
        else
          assemble (noticesFor pkgs.stdenv.hostPlatform.rust.rustcTarget) (
            if native == null then system else native
          ) nativeBuild;
      release.targets = builtins.seq checkedFiles (
        builtins.seq generate (
          builtins.mapAttrs (target: assemble releaseNotices.${target} target) selected
        )
      );
      release.notices = releaseNotices;
    };

  # A server crate: built, released by no target.
  backend =
    { workspace, crate }:
    {
      package = workspace.craneLib.buildPackage (
        pieceArgs workspace crate (crateManifest workspace crate)
      );
    };

  # A library crate: built and tested, with nothing to install or release.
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

  # The workspace's checks. `devShell` is the project's own dev shell: the
  # tests run with its `nativeBuildInputs`. `defaultPackage` is what `build`
  # builds, the project's `packages.default`.
  checks =
    {
      workspace,
      devShell,
      defaultPackage ? workspace.defaultPackage,
    }:
    let
      inherit (workspace)
        craneLib
        fmtCraneLib
        commonArgs
        cargoArtifacts
        src
        ;
    in
    {
      build = defaultPackage;
      clippy = craneLib.cargoClippy (
        commonArgs
        // {
          inherit cargoArtifacts;
          cargoClippyExtraArgs = "--all-targets --all-features -- --deny warnings";
        }
      );
      fmt = fmtCraneLib.cargoFmt {
        inherit src;
      };
      test = craneLib.cargoTest (
        commonArgs
        // {
          inherit cargoArtifacts;
          # `commonArgs` skips the tests for the packages; this check runs them.
          doCheck = true;
          # Tests may shell out to what the dev shell provides, such as git and jj.
          nativeBuildInputs = devShell.nativeBuildInputs;
        }
      );
    };
}
