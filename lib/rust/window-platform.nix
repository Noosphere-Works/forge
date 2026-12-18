# What a desktop app's window needs, by engine, on each system it
# builds on: the build's inputs, and the libraries a window process
# opens by name, whose directories are its run path. On macOS
# nixpkgs' default SDK links either toolkit and the default linker
# suffices, so nothing is added. On Linux each engine's set is its
# own (`desktop/<engine>/window.nix`): the build finds its libraries
# through pkg-config, and the window opens its list of libraries by
# name. A window people run reads the host's GPU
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
{ pkgs, system }:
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
    # Each engine's own set, in its directory under `desktop/`.
    engines = {
      gpui = import ./desktop/gpui/window.nix pkgs;
      bevy = import ./desktop/bevy/window.nix pkgs;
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
  or (throw "forge rust.workspace: a desktop app builds on aarch64-darwin and x86_64-linux, so `window.devInputs`, `window.runEnvironment`, `window.testEnvironment` and `window.engines` have nothing for ${system}")
