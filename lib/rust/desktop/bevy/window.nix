# What a Bevy window needs on Linux, from `pkgs`, as Bevy's own Nix
# instructions list it: the build links ALSA, udev, Wayland and xkbcommon
# through pkg-config, and the window opens the Vulkan loader, X11,
# xkbcommon, Wayland and ALSA with its plugins by name, whose directories
# are its run path.
pkgs: {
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
}
