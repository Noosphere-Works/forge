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

  # The release targets a desktop app offers, each built on its own system.
  desktopTargets = [
    "darwin-aarch64"
    "linux-x86_64"
  ];

  # A crate whose manifest has `[package.metadata.np.desktop]`: a desktop
  # app, as np detects the kind. The key's presence decides, whatever its
  # value.
  isDesktop = manifest: (manifest.toml.package.metadata.np or { }) ? desktop;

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

  # `string`'s characters. Nix strings are bytes, so each character is a
  # UTF-8 lead byte with the continuation bytes (0x80 to 0xBF) after it.
  characters =
    lib: string:
    let
      # The second byte of the two-byte UTF-8 form of U+<hex>.
      secondByte = hex: builtins.substring 1 1 (builtins.fromJSON ''"\u${hex}"'');
      continuation = byte: byte >= secondByte "0080" && byte <= secondByte "00bf";
    in
    builtins.foldl' (
      found: byte:
      if found != [ ] && continuation byte then
        lib.init found ++ [ (lib.last found + byte) ]
      else
        found ++ [ byte ]
    ) [ ] (lib.stringToCharacters string);

  # The control characters, U+0001 to U+001F and U+007F to U+009F (U+0000
  # cannot be in a Nix string).
  controlCharacters =
    lib:
    map (code: builtins.fromJSON ''"\u${lib.fixedWidthString 4 "0" (lib.toHexString code)}"'') (
      lib.range 1 31 ++ lib.range 127 159
    );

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

  # A desktop app's `[package.metadata.np.desktop]` table, read for
  # `recipe`: the key as messages name it, the table, and its `title` and
  # `identifier`. Each value stops evaluation, naming the manifest, when it
  # is read and wrong.
  desktopDeclaration =
    {
      lib,
      recipe,
      manifest,
    }:
    let
      metadata = manifest.toml.package.metadata.np;
      key = "`[package.metadata.np.desktop]` in ${manifest.path}";
      declaration =
        if builtins.isAttrs metadata.desktop then
          metadata.desktop
        else
          throw "${recipe}: ${key} must be a table holding `title` (and `identifier` for macOS), not a value";
    in
    {
      inherit metadata key declaration;

      # `title`: the bundle's and the launcher entry's name. 1 to 15
      # characters (`CFBundleName`'s limit), none of `/ \ : * ? " < > |`
      # (it names a folder) and no control character.
      title =
        let
          value = declaration.title or null;
          found = characters lib value;
          count = builtins.length found;
          forbidden = lib.stringToCharacters ''/\:*?"<>|'';
          bad =
            lib.unique (builtins.filter (character: builtins.elem character forbidden) found)
            ++ lib.optional (builtins.any (
              character: builtins.elem character (controlCharacters lib)
            ) found) "a control character";
          rule = "1 to 15 characters, none of / \\ : * ? \" < > | and no control character";
        in
        if !builtins.isString value then
          throw "${recipe}: ${key} needs `title`, the app's name: ${rule}"
        else if count < 1 || count > 15 then
          throw "${recipe}: `title` in ${key} has ${toString count} characters; it must be ${rule}"
        else if bad != [ ] then
          throw "${recipe}: `title` in ${key} holds ${builtins.concatStringsSep ", " bad}; it must be ${rule}"
        else
          value;

      # `identifier`: the macOS bundle identifier, a reverse-DNS name the
      # owner chooses (letters, digits and `-` in two or more parts joined
      # by `.`), or null when absent. Only a bundle needs one.
      identifier =
        let
          value = declaration.identifier or null;
        in
        if value == null then
          null
        else if
          builtins.isString value && builtins.match "[A-Za-z0-9-]+([.][A-Za-z0-9-]+)+" value != null
        then
          value
        else
          throw "${recipe}: `identifier` in ${key} must be a reverse-DNS name: letters, digits and `-` in two or more parts joined by `.`, as org.example.app";
    };

  # What every desktop app ships around its binary, whatever its engine: the
  # macOS bundle and the Linux install prefix, with the icon, the bundle's
  # `Info.plist` and the launcher entry they hold. `title` and `identifier`
  # come from `desktopDeclaration`.
  desktopParts =
    {
      workspace,
      recipe,
      crate,
      version,
      title,
      identifier,
    }:
    let
      inherit (workspace) pkgs;
      inherit (pkgs) lib;

      # `icon.png` beside the crate's `Cargo.toml`, read from the workspace's
      # root rather than its source, so a new icon rebuilds only what holds
      # it.
      iconPath = "${workspace.crateDir}/${crate}/icon.png";
      icon =
        if builtins.pathExists (workspace.root + "/${iconPath}") then
          workspace.root + "/${iconPath}"
        else
          throw "${recipe}: ${crate} has no ${iconPath}, the app's icon";
      # Exact squares, as PNG with an alpha channel and no time stamps.
      resize = size: dest: ''
        magick ${icon} -resize ${toString size}x${toString size}! -strip PNG32:${dest}
      '';
      icns = pkgs.runCommand "${crate}-icns" { nativeBuildInputs = [ pkgs.imagemagick ]; } (
        lib.concatMapStrings (size: resize size "icon_${toString size}.png") iconSizes
        + ''
          ${pkgs.libicns}/bin/png2icns $out ${
            lib.concatMapStringsSep " " (size: "icon_${toString size}.png") iconSizes
          }
        ''
      );
      iconSizes = [
        16
        32
        128
        256
        512
        1024
      ];

      app = "${title}.app";
      plist = pkgs.writeText "${crate}-Info.plist" (
        lib.generators.toPlist { escape = true; } {
          CFBundleExecutable = crate;
          CFBundleIdentifier = identifier;
          CFBundleName = title;
          CFBundleDisplayName = title;
          CFBundleShortVersionString = version;
          CFBundleVersion = version;
          CFBundlePackageType = "APPL";
          CFBundleIconFile = "AppIcon";
          CFBundleInfoDictionaryVersion = "6.0";
          LSMinimumSystemVersion = pkgs.stdenv.hostPlatform.darwinMinVersion;
          NSHighResolutionCapable = true;
        }
      );

      entry = pkgs.writeText "${crate}.desktop" ''
        [Desktop Entry]
        Type=Application
        Name=${title}
        Exec=${crate}
        Icon=${crate}
        StartupWMClass=${crate}
        Terminal=false
      '';
      vendor = workspace.craneLib.vendorCargoDeps { inherit (workspace) src; };
    in
    {
      inherit
        icon
        app
        vendor
        ;

      # The bundle, `$out/<title>.app`: `Info.plist`, the app alone in
      # `MacOS/`, its icon, then what `extra` adds under `$contents`, then
      # `places` (`place` calls for declared files). codesign does not
      # police where code lies, so every file is judged by its type: Mach-O
      # code only at `MacOS/<crate>`, in `Helpers/` (where only flat Mach-O
      # files go) or under `Frameworks/`. A `runCommand` has no fixup phase,
      # so nothing is stripped or re-signed; copies dereference links, so the
      # bundle holds none. The release job seals it.
      bundle =
        {
          binary,
          extra ? "",
          places ? "",
        }:
        pkgs.runCommand "${crate}-${version}"
          {
            nativeBuildInputs = [ pkgs.file ];
            passthru = {
              inherit binary;
              bundle = app;
              inherit version;
            };
          }
          (
            ''
              app="$out"/${lib.escapeShellArg app}
              contents=$app/Contents
            ''
            + placeFunction {
              inherit recipe;
              target = "darwin-aarch64";
              base = "$contents";
            }
            + ''
              mkdir -p "$contents/MacOS" "$contents/Resources"
              cp ${plist} "$contents/Info.plist"
              cp ${binary}/bin/${crate} "$contents/MacOS/${crate}"
              cp ${icns} "$contents/Resources/AppIcon.icns"
              chmod -R u+w "$app"
            ''
            + extra
            + places
            + ''
              find "$app" -type l > "$TMPDIR/links"
              if [ -s "$TMPDIR/links" ]; then
                echo "${recipe}: ${app} holds symlinks:" >&2
                cat "$TMPDIR/links" >&2
                exit 1
              fi
              : > "$TMPDIR/misplaced"
              if [ -d "$contents/Helpers" ]; then
                find "$contents/Helpers" -mindepth 1 -type d | while IFS= read -r path; do
                  echo "  ''${path#"$contents/"}: Helpers/ is flat, holding helper tools alone" >> "$TMPDIR/misplaced"
                done
              fi
              find "$app" -type f | LC_ALL=C sort | while IFS= read -r path; do
                relative=''${path#"$contents/"}
                case $(file -b "$path") in
                  Mach-O*) code=yes ;;
                  *) code= ;;
                esac
                case "$relative" in
                  MacOS/${crate} | Frameworks/*) ;;
                  Helpers/*/*) ;;
                  Helpers/*)
                    [ -n "$code" ] || echo "  $relative: Helpers/ holds helper tools, Mach-O code, and this is not" >> "$TMPDIR/misplaced"
                    ;;
                  *)
                    [ -z "$code" ] || echo "  $relative: Mach-O code goes in Helpers/ (helper tools, flat) or under Frameworks/" >> "$TMPDIR/misplaced"
                    ;;
                esac
              done
              if [ -s "$TMPDIR/misplaced" ]; then
                echo "${recipe}: ${app}'s Contents/ holds files where they do not belong:" >&2
                cat "$TMPDIR/misplaced" >&2
                exit 1
              fi
            ''
          );

      # The Linux install prefix: `bin/<crate>` when `binary` is a build, the
      # launcher entry named for the crate (the window's `app_id`, so its
      # name and `StartupWMClass` match the window), the icon, then
      # `places`, then what `extra` adds under `$out`. As a release target it
      # has no binary: the release binary is built outside Nix, on a runner
      # whose glibc sets the floor, with what `native` gives (its
      # `passthru.native`), and placed at `bin/<crate>`.
      linuxPrefix =
        {
          binary,
          native ? null,
          extra ? "",
          places ? "",
        }:
        pkgs.runCommand "${crate}-${version}"
          {
            nativeBuildInputs = [ pkgs.imagemagick ];
            passthru = {
              inherit version;
            }
            // (if binary == null then { inherit native; } else { inherit binary; });
            meta.mainProgram = crate;
          }
          (
            placeFunction {
              inherit recipe;
              target = "linux-x86_64";
              base = "$out";
            }
            + ''
              mkdir -p $out/share/applications $out/share/icons/hicolor/512x512/apps
            ''
            + lib.optionalString (binary != null) ''
              mkdir -p $out/bin
              cp ${binary}/bin/${crate} $out/bin/${crate}
            ''
            + ''
              cp ${entry} $out/share/applications/${crate}.desktop
            ''
            + resize 512 "$out/share/icons/hicolor/512x512/apps/${crate}.png"
            + ''
              chmod -R u+w $out
            ''
            + places
            + extra
          );

      # What the release job needs to build a Linux binary outside Nix,
      # whatever the engine: the flake's toolchain, the vendored crates, the
      # runner and its glibc. Each engine adds its cargo arguments and its
      # packages.
      linuxNative = {
        inherit crate;
        triple = "x86_64-unknown-linux-gnu";
        # The build toolchain, without `rust-src`: with it, rustc
        # maps std's `/rustc/<commit>/` paths back to the store,
        # and panic locations would name it.
        toolchain = workspace.buildToolchain;
        # The crates the Nix build vendored, read `--offline`
        # through `<vendor>/config.toml`.
        inherit vendor;
        # The linker is the runner's `cc`, not the toolchain's
        # `ld.lld`, whose Nix wrapper adds a run path. The
        # vendored crates' paths are remapped, so their panic
        # locations name `/cargo/vendor/…`, not the store.
        rustflags = "-C linker-features=-lld --remap-path-prefix=${vendor}=/cargo/vendor";
        # The runner builds against its own glibc, which sets
        # the floor: the two move together.
        runner = "ubuntu-22.04";
        glibc = "2.35";
      };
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
      # With a Bevy app in the workspace, the dev toolchain also carries the
      # `wasm32-unknown-unknown` std its web build compiles against.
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
        ++ pkgs.lib.optional (bevyMembers != [ ]) fenixPkgs.targets."wasm32-unknown-unknown".stable.rust-std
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
      # opens by name, which `runEnvironment` puts on its library path. On
      # macOS nixpkgs' default SDK links either toolkit and the default
      # linker suffices, so nothing is added. On Linux the build finds the
      # window libraries through pkg-config; a gpui window opens Wayland,
      # the Vulkan loader and libglvnd by name, a Bevy window Bevy's own
      # list (its Nix instructions: the Vulkan loader, X11, xkbcommon,
      # Wayland and ALSA with its plugins), and the loader reads only
      # nixpkgs' Mesa drivers and NixOS's system drivers, never a host's.
      windowPlatform =
        let
          none = {
            nativeBuildInputs = [ ];
            buildInputs = [ ];
            libraries = [ ];
          };
        in
        {
          aarch64-darwin = {
            engines = {
              gpui = none;
              bevy = none;
            };
            runEnvironment = _libraries: { };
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
            runEnvironment = libraries: {
              LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath libraries;
              VK_DRIVER_FILES = "${pkgs.mesa}/share/vulkan/icd.d:/run/opengl-driver/share/vulkan/icd.d";
            };
          };
        }
        .${system}
          or (throw "forge rust.workspace: a desktop app builds on aarch64-darwin and x86_64-linux, so `window.devInputs`, `window.runEnvironment` and `window.engines` have nothing for ${system}");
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
      # The `wasm-bindgen` CLI a Bevy app's web build runs: the version the
      # workspace's `Cargo.lock` locks, from the project's own nixpkgs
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
          standIn "Cargo.lock locks no wasm-bindgen, so forge cannot tell which wasm-bindgen CLI the web build needs: the web build of a Bevy app needs the wasm-bindgen crate, which Bevy brings for wasm32-unknown-unknown. Check that Cargo.lock is the workspace's current one, then re-enter the dev shell."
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
      # A Bevy app's web build: the build toolchain with the
      # `wasm32-unknown-unknown` std, and the same nixpkgs.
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
      # shell to take: `inputsFrom = [ window.devInputs ]`, and
      # `window.runEnvironment` given to window processes alone.
      window = {
        members = desktopMembers;
        # A shell used only to carry the inputs: never entered or built.
        devInputs = pkgs.mkShell {
          name = "window-inputs";
          inherit (carriedWindow) nativeBuildInputs buildInputs;
        };
        inherit (carriedWindow) runEnvironment;
        # Each engine's own set, whatever the workspace holds: `rust.desktop`
        # builds a gpui app with gpui's alone.
        engines = {
          gpui = windowInputs [ "gpui" ];
          bevy = windowInputs [ "bevy" ];
        };
      };
      inherit wasmBindgen;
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
      };

  # A desktop app's crate, marked by `[package.metadata.np.desktop]`: its
  # build with what its window needs, built on its own dependencies, and
  # what it ships on this build system. On `aarch64-darwin`, the
  # `<title>.app` bundle; on `x86_64-linux`, the install prefix around the
  # binary, whose release build happens outside Nix. `targets` and `files`
  # mean what they mean for `cli`, over the targets a desktop app offers;
  # a `darwin-aarch64` path in `files` is relative to the bundle's
  # `Contents/`. A crate without the key is refused, as is a Bevy app,
  # which `bevy` builds.
  desktop =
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
        window
        ;
      inherit (pkgs) lib;
      recipe = "forge rust.desktop";
      manifest = crateManifest workspace crate;
      args = pieceArgs workspace crate manifest;
      inherit (args) version;
      inherit (desktopDeclaration { inherit lib recipe manifest; })
        metadata
        key
        declaration
        title
        identifier
        ;
      parts = desktopParts {
        inherit
          workspace
          recipe
          crate
          version
          title
          identifier
          ;
      };
      inherit (parts) app;

      # The archives a desktop app's build system offers. Each is built
      # lazily, so a system's own is the only one evaluated.
      offered =
        if system == "aarch64-darwin" then
          { darwin-aarch64 = bundle; }
        else if system == "x86_64-linux" then
          { linux-x86_64 = linuxPrefix null; }
        else
          { };
      selected = selectTargets {
        inherit
          lib
          recipe
          offered
          targets
          manifest
          ;
        noun = "the desktop app";
        known = desktopTargets;
      };
      # This system's own target, when the piece releases it: `package`
      # is its build, and otherwise empty.
      native = nativeTargets.${system} or null;
      packaged = native != null && selected ? ${native};

      # The build: `--locked --package <crate>` on dependencies of its own
      # (the workspace's shared ones leave the desktop apps out), with what
      # a gpui window needs on this system: gpui's set alone, never the dev
      # shell's union, so a Bevy app beside it changes nothing here.
      gpuiWindow = window.engines.gpui;
      windowArgs = {
        inherit (gpuiWindow) nativeBuildInputs buildInputs;
      };
      buildArgs =
        args
        // windowArgs
        // {
          cargoArtifacts = workspace.dependenciesOf craneLib (
            workspace.commonArgs // windowArgs // { inherit (args) cargoExtraArgs; }
          );
        };
      # On macOS, the store's libiconv relinked to macOS's own and re-signed.
      # `portableDarwin` brings its own `nativeBuildInputs`; the window's are
      # kept beside them.
      portable = portableDarwin {
        inherit pkgs;
        binaries = [ "bin/${crate}" ];
      };
      darwinBuild = craneLib.buildPackage (
        buildArgs
        // portable
        // {
          nativeBuildInputs = buildArgs.nativeBuildInputs ++ portable.nativeBuildInputs;
        }
      );
      # On Linux, linked in Nix with a run path to the libraries the window
      # opens by name: the build NixOS runs.
      linuxBuild = craneLib.buildPackage (
        buildArgs
        // {
          postFixup = ''
            patchelf --add-rpath ${lib.escapeShellArg gpuiWindow.runEnvironment.LD_LIBRARY_PATH} "$out/bin/${crate}"
          '';
        }
      );

      # The paths forge writes in a target: in the bundle's `Contents/`, or
      # in the Linux prefix.
      owned =
        target:
        {
          darwin-aarch64 = [
            "Info.plist"
            "MacOS"
            "Resources/AppIcon.icns"
            "_CodeSignature"
          ];
          linux-x86_64 = [
            "bin/${crate}"
            "share/applications/${crate}.desktop"
            "share/icons/hicolor/512x512/apps/${crate}.png"
          ];
        }
        .${target};
      where = "${recipe}: `files` for ${crate}";
      # `files`, once every target this system builds has a key and every
      # entry passes `checkFiles`. In a bundle a path is `Helpers/<name>`
      # (helper tools, flat), or lies under `Frameworks/` or `Resources/`,
      # Apple's places for them.
      missing = builtins.filter (target: !(files ? ${target})) (builtins.attrNames selected);
      bundlePaths = builtins.filter (
        path: builtins.match "Helpers/[^/]+|(Frameworks|Resources)/.+" path == null
      ) (builtins.attrNames (files.darwin-aarch64 or { }));
      checkedFiles =
        if files == { } then
          files
        else if !builtins.isAttrs files then
          throw "${where}: must be an attribute set keyed by release target"
        else if missing != [ ] then
          throw "${where}: no key for ${builtins.concatStringsSep ", " missing}, which ${system} builds; give `{ }` for a target with nothing extra"
        else
          builtins.seq
            (checkFiles {
              inherit
                lib
                files
                owned
                where
                ;
              known = desktopTargets;
            })
            (
              if bundlePaths != [ ] then
                throw "${where}: darwin-aarch64 ${
                  builtins.concatStringsSep ", " (map (path: "\"${path}\"") bundlePaths)
                }: a path in the bundle's Contents/ is Helpers/<name> for a helper tool, or lies under Frameworks/ or Resources/"
              else
                files
            );
      places =
        target:
        lib.concatMapStrings (path: ''
          place ${lib.escapeShellArg path} ${lib.escapeShellArg "${checkedFiles.${target}.${path}}"}
        '') (builtins.attrNames (checkedFiles.${target} or { }));

      bundle = parts.bundle {
        binary = darwinBuild;
        places = places "darwin-aarch64";
      };

      # The Linux prefix around `binary`, or, as the release target, around
      # none, with what the release job needs to build `bin/<crate>` with
      # the flake's toolchain and the runner's C toolchain and libraries.
      linuxPrefix =
        binary:
        parts.linuxPrefix {
          inherit binary;
          native = parts.linuxNative // {
            # cargo's arguments after `--package <crate>`, and the profile
            # whose folder under `target/<triple>/` holds the binary.
            cargoArgs = [ "--release" ];
            profile = "release";
            # The apt packages the build links against (the image's
            # own `pkgconf` finds them), and those a run needs.
            packages = [
              "libxkbcommon-dev"
              "libxkbcommon-x11-dev"
              "libxcb1-dev"
              "libfontconfig-dev"
            ];
            runtime = [
              "libxkbcommon0"
              "libxkbcommon-x11-0"
              "libxcb1"
              "libvulkan1"
              "libwayland-client0"
              "libx11-xcb1"
              "libegl1"
            ];
            # The shared libraries the binary may name.
            needed = [
              "libxcb.so.1"
              "libxkbcommon.so.0"
              "libxkbcommon-x11.so.0"
              "libgcc_s.so.1"
              "libm.so.6"
              "libc.so.6"
              "ld-linux-x86-64.so.2"
            ];
          };
          places = places "linux-x86_64";
        };

      # The app on this system, for `nix build` and `nix run`: on macOS
      # `Applications/<title>.app` with `bin/<crate>` linking to its
      # executable; on Linux the prefix with the Nix build.
      darwinPackage =
        pkgs.runCommand "${crate}-${version}"
          {
            passthru = {
              binary = darwinBuild;
              bundle = app;
              inherit version;
            };
            meta.mainProgram = crate;
          }
          ''
            mkdir -p $out/Applications $out/bin
            cp -R ${bundle}/${lib.escapeShellArg app} $out/Applications/
            ln -s ../Applications/${lib.escapeShellArg "${app}/Contents/MacOS/${crate}"} $out/bin/${crate}
          '';

      # Every check on the manifest and `files` this system's outputs need:
      # `generate` refused, the key a table, a valid `title`, an
      # `identifier` valid when present and present when this system builds
      # the bundle.
      checked = builtins.seq declaration (
        builtins.seq title (
          builtins.seq identifier (
            builtins.seq (
              if (metadata ? generate) then
                throw "${recipe}: `[package.metadata.np] generate` in ${manifest.path} is a CLI's: a desktop app ships no man page or completions"
              else if selected ? darwin-aarch64 && identifier == null then
                throw "${recipe}: ${key} needs `identifier`, the macOS bundle identifier (a reverse-DNS name, as org.example.app), to build ${title}.app"
              else
                true
            ) checkedFiles
          )
        )
      );
    in
    # np reads the same key, so a desktop recipe for an unmarked crate means
    # np and forge disagree on its kind.
    if !isDesktop manifest then
      throw "${recipe}: ${manifest.path} has no `[package.metadata.np.desktop]`, so ${crate} is not a desktop app: give it that key, or build it with the recipe for its kind, as np does"
    # A Bevy app has a recipe of its own, which np binds for one.
    else if engineOf manifest.toml == "bevy" then
      throw "${recipe}: ${key} sets `engine = \"bevy\"`, so ${crate} is a Bevy app: build it with `rust.bevy`, as np does for a Bevy app"
    else
      {
        package = builtins.seq checked (
          if !packaged then
            pkgs.runCommand "${crate}-${version}" { } "mkdir -p $out"
          else if system == "aarch64-darwin" then
            darwinPackage
          else
            linuxPrefix linuxBuild
        );
        release.targets = builtins.seq checked selected;
      };

  # A Bevy app's crate: a desktop app whose `[package.metadata.np.desktop]`
  # sets `engine = "bevy"`. `package` is its web build, the site `np deploy`
  # serves, on every system. `release.targets` are its four targets, each
  # on the system that builds it: on `aarch64-darwin` the `<title>.app`
  # bundle built in Nix; on `x86_64-linux` the Linux and Windows install
  # prefixes around binaries the release job builds outside Nix, and the
  # web site. Every archive carries the crate's `assets/`. `release.refusal`
  # is why the web build cannot be made (the workspace's `wasm-bindgen`
  # stand-in), or null; the release refuses the piece with it before any
  # build.
  bevy =
    { workspace, crate }:
    let
      inherit (workspace)
        pkgs
        system
        craneLib
        window
        ;
      inherit (pkgs) lib;
      recipe = "forge rust.bevy";
      manifest = crateManifest workspace crate;
      args = pieceArgs workspace crate manifest;
      inherit (args) version;
      inherit (desktopDeclaration { inherit lib recipe manifest; })
        metadata
        key
        declaration
        title
        identifier
        ;
      parts = desktopParts {
        inherit
          workspace
          recipe
          crate
          version
          title
          identifier
          ;
      };

      # The crate's folder, read from the workspace's root rather than its
      # source, as the icon is, so new assets or a new page rebuild only
      # what holds them.
      crateFolder = "${workspace.crateDir}/${crate}";
      fromRoot = path: workspace.root + "/${crateFolder}/${path}";
      # `assets/`, Bevy's asset folder, when the crate has one.
      assets = if builtins.pathExists (fromRoot "assets") then fromRoot "assets" else null;
      # `web/`, the page around the web build: `web/index.html` and what it
      # loads beside the glue.
      page =
        if builtins.pathExists (fromRoot "web/index.html") then
          fromRoot "web"
        else
          throw "${recipe}: ${crate} has no ${crateFolder}/web/index.html, the page that loads its web build";
      # `assets/` copied under `dest` (a shell path), when the crate has it.
      copyAssets =
        dest:
        lib.optionalString (assets != null) ''
          mkdir -p "$(dirname ${dest})"
          cp -RL ${assets} ${dest}
          chmod -R u+w ${dest}
        '';

      # Every build of the app names the vendored crates by `/cargo/vendor`,
      # so no panic location in a binary or the wasm names the store.
      remap = "--remap-path-prefix=${parts.vendor}=/cargo/vendor";
      # The release configuration's cargo arguments, after
      # `--package <crate>`: Bevy's release profile, the window binary
      # alone, without the dev features the crate's defaults turn on.
      profile = "bevy-release";
      cargoArgs = [
        "--profile"
        profile
        "--bin"
        crate
        "--no-default-features"
      ];
      # A crane build of the release configuration with `lib`, on
      # dependencies of its own built the same way.
      releaseArgs =
        lib: extra:
        let
          buildArgs =
            workspace.commonArgs
            // extra
            // {
              cargoExtraArgs = "--locked --package ${crate} --bin ${crate} --no-default-features";
              CARGO_BUILD_RUSTFLAGS = remap;
              cargoVendorDir = parts.vendor;
            };
        in
        buildArgs
        // {
          pname = crate;
          inherit version;
          cargoArtifacts = workspace.dependenciesOf lib buildArgs;
        };

      # The web build: `wasm32-unknown-unknown` in Bevy's web release
      # profile with the workspace's wasm toolchain, bound by the
      # `wasm-bindgen` CLI `Cargo.lock` locks, then shrunk by `wasm-opt -Os`.
      webProfile = "bevy-web-release";
      wasm = workspace.wasm.craneLib.buildPackage (
        releaseArgs workspace.wasm.craneLib {
          CARGO_BUILD_TARGET = "wasm32-unknown-unknown";
          CARGO_PROFILE = webProfile;
        }
        // {
          installPhaseCommand = ''
            mkdir -p $out
            cp target/wasm32-unknown-unknown/${webProfile}/${crate}.wasm $out/
          '';
        }
      );
      bound =
        pkgs.runCommand "${crate}-wasm-${version}"
          {
            nativeBuildInputs = [
              workspace.wasmBindgen
              pkgs.binaryen
            ];
          }
          ''
            wasm-bindgen --target web --no-typescript --out-name ${crate} --out-dir bound ${wasm}/${crate}.wasm
            mkdir -p $out
            cp -R bound/. $out/
            chmod -R u+w $out
            wasm-opt -Os bound/${crate}_bg.wasm -o $out/${crate}_bg.wasm
          '';
      # The site: the page, the glue and the wasm beside it, and `assets/`.
      site =
        pkgs.runCommand "${crate}-${version}"
          {
            passthru = {
              inherit version;
              wasm = bound;
            };
          }
          (
            ''
              for name in ${crate}.js ${crate}_bg.wasm snippets assets; do
                if [ -e ${page}/"$name" ]; then
                  echo "${recipe}: ${crateFolder}/web/$name is a path the web build writes" >&2
                  exit 1
                fi
              done
              mkdir -p $out
              cp -RL ${page}/. $out/
              cp -R ${bound}/. $out/
              chmod -R u+w $out
            ''
            + copyAssets "$out/assets"
          );
      # The site with brotli and gzip copies of the wasm and the glue, which
      # a server sends to a browser that accepts them.
      webBundle =
        pkgs.runCommand "${crate}-${version}"
          {
            nativeBuildInputs = [ pkgs.brotli ];
            passthru = {
              inherit version site;
            };
          }
          ''
            mkdir -p $out/client
            cp -R ${site}/. $out/client/
            chmod -R u+w $out/client
            for file in $out/client/${crate}_bg.wasm $out/client/${crate}.js; do
              brotli -q 11 -k "$file"
              gzip -9 -n -k "$file"
            done
          '';

      # A start fails on a line of the app's output holding one of these:
      # a panic, or a line Bevy logs at `ERROR` (a missing asset is one).
      failures = [
        "panicked at"
        " ERROR "
      ];

      # The macOS app: the release configuration with Bevy's window inputs
      # (none on macOS), made portable as `portableDarwin` does.
      bevyWindow = window.engines.bevy;
      portable = portableDarwin {
        inherit pkgs;
        binaries = [ "bin/${crate}" ];
      };
      darwinBuild = craneLib.buildPackage (
        releaseArgs craneLib {
          inherit (bevyWindow) nativeBuildInputs buildInputs;
          CARGO_PROFILE = profile;
        }
        // portable
        // {
          nativeBuildInputs = bevyWindow.nativeBuildInputs ++ portable.nativeBuildInputs;
        }
      );

      offered =
        if system == "aarch64-darwin" then
          {
            darwin-aarch64 = parts.bundle {
              binary = darwinBuild;
              extra = copyAssets ''"$contents/Resources/assets"'';
            };
          }
        else if system == "x86_64-linux" then
          {
            linux-x86_64 = parts.linuxPrefix {
              binary = null;
              native = parts.linuxNative // {
                inherit cargoArgs profile failures;
                # Bevy's build packages on Ubuntu, and those a run needs:
                # ALSA and udev are linked, as is Wayland's client; X11,
                # xkbcommon and Vulkan are opened by name.
                packages = [
                  "libasound2-dev"
                  "libudev-dev"
                  "libwayland-dev"
                  "libxkbcommon-dev"
                ];
                runtime = [
                  "libasound2"
                  "libudev1"
                  "libwayland-client0"
                  "libxkbcommon0"
                  "libxkbcommon-x11-0"
                  "libx11-6"
                  "libx11-xcb1"
                  "libxcursor1"
                  "libxi6"
                  "libxrandr2"
                  "libvulkan1"
                ];
                # The shared libraries the binary may name.
                needed = [
                  "libasound.so.2"
                  "libudev.so.1"
                  "libwayland-client.so.0"
                  "libgcc_s.so.1"
                  "libm.so.6"
                  "libc.so.6"
                  "ld-linux-x86-64.so.2"
                ];
              };
              extra = copyAssets "$out/share/${crate}/assets";
            };
            # The prefix around `bin/<crate>.exe`, which the release job
            # compiles on a Windows runner with rustup at the build
            # toolchain's exact release and places.
            windows-x86_64 =
              pkgs.runCommand "${crate}-${version}"
                {
                  passthru = {
                    inherit version;
                    native = {
                      inherit
                        crate
                        cargoArgs
                        profile
                        failures
                        ;
                      os = "windows";
                      runner = "windows-2025";
                      triple = "x86_64-pc-windows-msvc";
                      toolchain = workspace.buildToolchain;
                      # The C runtime linked in, so the app needs no Visual
                      # C++ redistributable.
                      rustflags = "-C target-feature=+crt-static";
                      # The DLLs the `.exe` may import: each ships with
                      # Windows 10 and 11.
                      needed = [
                        "advapi32.dll"
                        "api-ms-win-core-synch-l1-2-0.dll"
                        "avrt.dll"
                        "bcrypt.dll"
                        "bcryptprimitives.dll"
                        "cfgmgr32.dll"
                        "combase.dll"
                        "comctl32.dll"
                        "d3d12.dll"
                        "dwmapi.dll"
                        "dxgi.dll"
                        "gdi32.dll"
                        "hid.dll"
                        "imm32.dll"
                        "kernel32.dll"
                        "ntdll.dll"
                        "ole32.dll"
                        "oleaut32.dll"
                        "opengl32.dll"
                        "propsys.dll"
                        "setupapi.dll"
                        "shell32.dll"
                        "shlwapi.dll"
                        "user32.dll"
                        "userenv.dll"
                        "uxtheme.dll"
                        "winmm.dll"
                        "ws2_32.dll"
                        "xinput1_4.dll"
                      ];
                      runtime = [ ];
                    };
                  };
                }
                (
                  ''
                    mkdir -p $out
                  ''
                  + copyAssets "$out/share/${crate}/assets"
                );
            web = site;
          }
        else
          { };

      # A key a Bevy app may not set in `[package.metadata.np]`, and why.
      refusedKeys = {
        targets = "a Bevy app releases every target (darwin-aarch64, linux-x86_64, windows-x86_64 and web), so it selects none";
        files = "a Bevy app's archives carry its assets/, not declared files";
        generate = "it is a CLI's: a Bevy app ships no man page or completions";
      };
      refused = builtins.filter (name: metadata ? ${name}) (builtins.attrNames refusedKeys);

      # Every check on the manifest and the crate's files: the key a table,
      # no key a Bevy app may not set, a valid `title`, an `identifier`
      # (every release builds the bundle), and the page and the icon.
      checked = builtins.seq declaration (
        builtins.seq
          (
            if refused != [ ] then
              let
                name = builtins.head refused;
              in
              throw "${recipe}: `[package.metadata.np] ${name}` in ${manifest.path}: ${refusedKeys.${name}}; remove it"
            else
              true
          )
          (
            builtins.seq title (
              builtins.seq identifier (
                builtins.seq (
                  if identifier == null then
                    throw "${recipe}: ${key} needs `identifier`, the macOS bundle identifier (a reverse-DNS name, as org.example.app): a Bevy app always releases ${title}.app"
                  else
                    true
                ) (builtins.seq page parts.icon)
              )
            )
          )
      );
    in
    # np reads the same key and engine, so this recipe for a crate np does
    # not take for a Bevy app means np and forge disagree on its kind.
    if !isDesktop manifest then
      throw "${recipe}: ${manifest.path} has no `[package.metadata.np.desktop]`, so ${crate} is not a Bevy app: give it that key with `engine = \"bevy\"`, or build it with the recipe for its kind, as np does"
    else if engineOf manifest.toml != "bevy" then
      throw "${recipe}: ${key} does not set `engine = \"bevy\"`, so ${crate} is a gpui app: build it with `rust.desktop`, as np does for one"
    else
      {
        package = builtins.seq checked webBundle;
        release = builtins.seq checked {
          targets = offered;
          refusal = workspace.wasmBindgen.refusal or null;
        };
      };

  # A server crate: built, released by no target. A desktop app is refused.
  backend =
    { workspace, crate }:
    let
      manifest = crateManifest workspace crate;
    in
    if isDesktop manifest then
      throw "forge rust.backend: ${manifest.path} has `[package.metadata.np.desktop]`, so ${crate} is a desktop app, not a backend: build it with `rust.desktop`, as np does for a crate with that key"
    else
      {
        package = workspace.craneLib.buildPackage (pieceArgs workspace crate manifest);
      };

  # A library crate: built, with nothing to install or release. A desktop
  # app is refused.
  library =
    { workspace, crate }:
    let
      manifest = crateManifest workspace crate;
    in
    if isDesktop manifest then
      throw "forge rust.library: ${manifest.path} has `[package.metadata.np.desktop]`, so ${crate} is a desktop app, not a library: build it with `rust.desktop`, as np does for a crate with that key"
    else
      {
        package = workspace.craneLib.buildPackage (
          pieceArgs workspace crate manifest
          // {
            # A library has nothing to install: the build compiles it and leaves
            # `$out` empty.
            installPhaseCommand = "mkdir -p $out";
          }
        );
      };
}
