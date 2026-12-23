# The desktop app recipes, one per engine: `lib.rust.gpui` and
# `lib.rust.bevy`, and what both read and ship. `helpers` are the ones
# `lib/rust/default.nix` shares.
helpers:
let
  inherit (helpers) placeFunction manifestValue;

  # A desktop app's `[package.metadata.np.desktop]` table, read for
  # `recipe`: its `[package.metadata.np]` table, and the `title` and
  # `identifier` it declares. Each value forge needs stops evaluation, with
  # the recipe's one message, when it is missing or not one forge can build
  # with; np refuses every declaration it does not accept (`np doctor`).
  desktopDeclaration =
    { recipe, manifest }:
    let
      metadata = manifest.toml.package.metadata.np or { };
      needed = manifestValue { inherit recipe manifest; };
      declaration = needed "`[package.metadata.np.desktop]`" builtins.isAttrs (metadata.desktop or null);
    in
    {
      inherit metadata;

      # `title`: the bundle's and the launcher entry's name.
      title = needed "`title` in `[package.metadata.np.desktop]`" (
        value: builtins.isString value && value != ""
      ) (declaration.title or null);

      # `identifier`: the macOS bundle identifier, which only a bundle
      # needs, so a recipe reads it only where it builds one.
      identifier = needed "`identifier` in `[package.metadata.np.desktop]`" builtins.isString (
        declaration.identifier or null
      );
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
        # The oldest glibc the binary runs on: Ubuntu 24.04's. The
        # release builds and starts it on the caller's
        # `linux_desktop_runner`, which must run this glibc; the
        # release job checks it, and the inspector refuses a binary
        # needing a newer one.
        glibc = "2.39";
      };
    };

  engineHelpers = helpers // {
    inherit desktopDeclaration desktopParts;
  };
in
{
  gpui = import ./gpui engineHelpers;
  bevy = import ./bevy engineHelpers;
}
