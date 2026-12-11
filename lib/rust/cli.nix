# `lib.rust.cli`: a command-line crate's recipe.
{
  crateManifest,
  pieceArgs,
  portableDarwin,
  knownTargets,
  nativeTargets,
  isDesktop,
  selectTargets,
  placeFunction,
  checkFiles,
  ...
}:
let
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
in
# A command-line crate: its build, and the portable binaries it ships
# on this build system, each assembled as an install prefix. `targets` is
# the piece's set; without it, the crate's own `[package.metadata.np]
# targets` in its `Cargo.toml`; with neither, every archive this system
# offers. `files` adds declared files to each prefix, keyed by target and
# then by path in the prefix. A crate
# whose manifest lists `[package.metadata.np] generate` kinds ships, in
# every prefix, what its native build prints for `--generate <kind>`. A
# crate with `[package.metadata.np.desktop]` is refused.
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
  selected = selectTargets {
    inherit
      lib
      offered
      targets
      manifest
      ;
    recipe = "forge rust.cli";
    noun = "the CLI";
    known = knownTargets;
  };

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
        placeFunction {
          recipe = "forge rust.cli";
          inherit target;
          base = "$out";
        }
        + ''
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
if isDesktop manifest then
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
  }
