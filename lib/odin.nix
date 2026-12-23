# The Odin recipe: a command-line tool built from its own folder,
# `<root>/<odinDir>/<name>`, whose `piece.toml` holds its version.
#
# The compiler is the caller's nixpkgs' `odin`. forge offers a tool each build
# system's own target, always: `linux-x86_64` on `x86_64-linux` and
# `darwin-aarch64` on `aarch64-darwin`.
let
  nativeTargets = {
    x86_64-linux = "linux-x86_64";
    aarch64-darwin = "darwin-aarch64";
  };
in
{
  cli =
    {
      pkgs,
      system,
      root,
      name,
      odinDir ? "odin",
    }:
    let
      inherit (pkgs) lib;
      src = lib.cleanSource (root + "/${odinDir}/${name}");
      version =
        (builtins.fromTOML (builtins.readFile (root + "/${odinDir}/${name}/piece.toml"))).package.version
          or null;
      common = {
        pname = name;
        version = if builtins.isString version then version else "0.0.0";
        inherit src;
        strictDeps = true;
        installPhase = ''
          runHook preInstall
          install -Dm755 ${lib.escapeShellArg name} "$out/bin/${name}"
          runHook postInstall
        '';
        meta.mainProgram = name;
      };
      # A static binary, which runs on any Linux: Odin's own link is against
      # the C library of the system it runs on, so Odin writes an object and
      # musl's toolchain links it.
      static = pkgs.pkgsStatic.stdenv.mkDerivation (
        common
        // {
          nativeBuildInputs = [ pkgs.odin ];
          buildPhase = ''
            runHook preBuild
            odin build . -build-mode:obj -out:tool.o -o:speed
            $CC -static tool*.o -lm -o ${lib.escapeShellArg name}
            runHook postBuild
          '';
        }
      );
      # Odin links as the system does; on macOS that is against its own
      # libraries alone, and the binary is signed again after the fixup.
      linked = pkgs.stdenv.mkDerivation (
        common
        // {
          nativeBuildInputs = [
            pkgs.odin
          ]
          ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin pkgs.darwin.autoSignDarwinBinariesHook;
          buildPhase = ''
            runHook preBuild
            odin build . -out:${lib.escapeShellArg name} -o:speed
            runHook postBuild
          '';
        }
      );
      native = nativeTargets.${system} or null;
      build = if system == "x86_64-linux" then static else linked;
    in
    {
      package = build;
      release.targets = lib.optionalAttrs (native != null) { ${native} = build; };
    };
}
