# `lib.rust.gpui`: a gpui desktop app's recipe.
{
  crateManifest,
  pieceArgs,
  portableDarwin,
  nativeTargets,
  isDesktop,
  engineOf,
  selectTargets,
  checkFiles,
  desktopDeclaration,
  desktopParts,
  ...
}:
let
  # The release targets a desktop app offers, each built on its own system.
  desktopTargets = [
    "darwin-aarch64"
    "linux-x86_64"
  ];
in
# A desktop app's crate, marked by `[package.metadata.np.desktop]`: its
# build with what its window needs, built on its own dependencies, and
# what it ships on this build system. On `aarch64-darwin`, the
# `<title>.app` bundle; on `x86_64-linux`, the install prefix around the
# binary, whose release build happens outside Nix. `targets` and `files`
# mean what they mean for `cli`, over the targets a desktop app offers;
# a `darwin-aarch64` path in `files` is relative to the bundle's
# `Contents/`. With `[package.metadata.np.web]` it also has `web`, its
# web build (`web.nix`), on every system; without that key, none. A
# crate without the desktop key is refused, as is a Bevy app, which
# `bevy` builds.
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
  recipe = "forge rust.gpui";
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

  # The web build, when the manifest declares `[package.metadata.np.web]`.
  web =
    if metadata ? web then
      import ./web.nix {
        inherit
          workspace
          recipe
          crate
          manifest
          version
          ;
      }
    else
      null;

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
  # shell's union of every engine present, so another app beside it
  # changes nothing here.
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
        patchelf --add-rpath ${lib.escapeShellArg gpuiWindow.runPath} "$out/bin/${crate}"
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
  # the bundle, and a valid web `limit` when the web key is there.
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
        ) (builtins.seq (if web == null then null else web.limit) checkedFiles)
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
  }
  # The web build, on every system, only for an app that declares one.
  // lib.optionalAttrs (web != null) {
    web = builtins.seq checked web.bundle;
  }
