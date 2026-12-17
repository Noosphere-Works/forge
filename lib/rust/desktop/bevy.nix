# `lib.rust.bevy`: a Bevy app's recipe.
{
  crateManifest,
  pieceArgs,
  portableDarwin,
  isDesktop,
  engineOf,
  desktopDeclaration,
  desktopParts,
  ...
}:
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
          # The release job's start from the archive reads them.
          passthru = { inherit failures; };
        };
      }
    else if system == "x86_64-linux" then
      {
        linux-x86_64 = parts.linuxPrefix {
          binary = null;
          native = parts.linuxNative // {
            inherit cargoArgs profile failures;
            # Bevy's build packages on Ubuntu 22.04, and those a run
            # needs, as a release of a Bevy 0.20 app with 2D and audio
            # measures them: ALSA, udev and Wayland's client are linked
            # (the binary's NEEDED), so their development packages are
            # the build's; X11, xkbcommon and Vulkan are opened by name,
            # and the running app loads these packages' libraries (and
            # their dependencies, which apt installs with them).
            packages = [
              "libasound2-dev"
              "libudev-dev"
              "libwayland-dev"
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
                  triple = "x86_64-pc-windows-msvc";
                  toolchain = workspace.buildToolchain;
                  # The C runtime linked in, so the app needs no Visual
                  # C++ redistributable.
                  rustflags = "-C target-feature=+crt-static";
                  # The DLLs the `.exe` may import: each ships with
                  # Windows 10 and 11. A small Bevy 0.20 app with 2D and
                  # audio, built on `windows-2025`, imports 21 of them;
                  # Direct3D 12 it loads at run time.
                  needed = [
                    "advapi32.dll"
                    "api-ms-win-core-synch-l1-2-0.dll"
                    "api-ms-win-core-winrt-l1-1-0.dll"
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
                    "pdh.dll"
                    "powrprof.dll"
                    "propsys.dll"
                    "psapi.dll"
                    "setupapi.dll"
                    "shell32.dll"
                    "shlwapi.dll"
                    "uiautomationcore.dll"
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
    web = "it declares a gpui app's web build: a Bevy app's web build is its package, with no size limit";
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
  }
