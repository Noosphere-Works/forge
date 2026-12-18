# What a gpui window needs on Linux, from `pkgs`: the build finds its
# libraries through pkg-config, and the window opens Wayland, the Vulkan
# loader and libglvnd by name, whose directories are its run path.
pkgs: {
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
}
