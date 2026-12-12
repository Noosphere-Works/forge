# What the per-piece release workflows' `binary` job
# (`.github/actions/release-binary`) runs from the forge a project's flake
# pins, so a check that changes moves with forge's input.
{
  # `inspect { pkgs }`: the program that judges a release target's install
  # prefix before it is packed (`inspect <target> <prefix> <piece> <kind>`):
  # every file in it, by `file`'s reading, against the rules for its target
  # and, for a desktop app, its bundle's (`release/inspect.sh`). `codesign`
  # and `plutil` come from `PATH`, the runner's `/usr/bin`; `otool` and
  # `lipo` come with it on Darwin only, so a Mach-O file and a bundle are
  # inspected on macOS alone.
  inspect =
    { pkgs }:
    pkgs.writeShellApplication {
      name = "forge-release-inspect";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.file
        pkgs.findutils
        pkgs.gawk
        pkgs.gnugrep
        # readelf, and objdump that reads PE import tables.
        pkgs.binutils-unwrapped-all-targets
      ]
      ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isDarwin [ pkgs.cctools ];
      text = builtins.readFile ./release/inspect.sh;
    };
}
