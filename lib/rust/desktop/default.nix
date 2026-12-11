# The desktop app recipes, one per engine: `lib.rust.desktop` (gpui) and
# `lib.rust.bevy`, and what both read and ship. `helpers` are the ones
# `lib/rust/default.nix` shares.
helpers:
let
  inherit (helpers) placeFunction;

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
      # `places` (`place` calls for declared files), with `passthru` added to
      # its own. codesign does not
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
          passthru ? { },
        }:
        pkgs.runCommand "${crate}-${version}"
          {
            nativeBuildInputs = [ pkgs.file ];
            passthru = {
              inherit binary;
              bundle = app;
              inherit version;
            }
            // passthru;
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
      # whatever the engine: the flake's toolchain, the vendored crates and
      # the glibc floor. Each engine adds its cargo arguments and its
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
        # The oldest glibc the binary runs on: Ubuntu 22.04's. The
        # release builds and starts it on the caller's
        # `linux_desktop_runner`, which must run this glibc; the
        # release job checks it, and the inspector refuses a binary
        # needing a newer one.
        glibc = "2.35";
      };
    };

  engineHelpers = helpers // {
    inherit desktopDeclaration desktopParts;
  };
in
{
  desktop = import ./gpui.nix engineHelpers;
  bevy = import ./bevy.nix engineHelpers;
}
