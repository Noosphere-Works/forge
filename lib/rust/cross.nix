# The cross-compilation package sets and toolchains of the release targets
# a workspace builds on another target: Windows, static Linux (musl), the
# web (wasm32) and Intel Mac.
{
  pkgs,
  system,
  fenixPkgs,
  buildComponents,
}:
{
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
  # A web build, a Bevy app's or a gpui app's: the build toolchain with
  # the `wasm32-unknown-unknown` std, and the same nixpkgs.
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
}
