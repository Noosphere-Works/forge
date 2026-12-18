# `lib.rust.gpui`: a gpui desktop app's recipe.
{
  crateManifest,
  pieceArgs,
  portableDarwin,
  nativeTargets,
  selectTargets,
  manifestValue,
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
# web build (`web.nix`), on every system; without that key, none. np
# binds this recipe to a gpui app and refuses what its manifest may not
# declare (`np doctor`).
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
  inherit (desktopDeclaration { inherit recipe manifest; })
    metadata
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
          manifestValue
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

  # What this system's outputs need of the manifest and `files`, read
  # before anything builds: the `title`, the `identifier` where this system
  # releases the bundle, the web `limit` when the web key is there, and the
  # declared files. np is the validator of what the manifest declares
  # (`np doctor`); forge stops only on a value it cannot build with.
  checked = builtins.seq title (
    builtins.seq (if selected ? darwin-aarch64 then identifier else null) (
      builtins.seq (if web == null then null else web.limit) checkedFiles
    )
  );
in
{
  package = builtins.seq checked (
    if !packaged then
      pkgs.runCommand "${crate}-${version}" { } "mkdir -p $out"
    else if system == "aarch64-darwin" then
      darwinPackage
    else
      linuxPrefix linuxBuild
  )
  # The web build rides on the package as `web`, so an image of the
  # flake's package (`lib.image`, kind `gpui-web`) finds it.
  // lib.optionalAttrs (web != null) {
    web = web.bundle;
  };
  release.targets = builtins.seq checked selected;
}
# The web build, on every system, only for an app that declares one.
// lib.optionalAttrs (web != null) {
  web = builtins.seq checked web.bundle;
}
