# forge's checks, the `checks` its flake exposes for `system`, built with
# forge's own `pkgs`: on `x86_64-linux` and `aarch64-darwin`, none
# elsewhere. `forge` is forge's library, `flake.lib`.
{
  pkgs,
  system,
  forge,
}:
let
  inherit (forge) tools;
in
pkgs.lib.optionalAttrs (system == "x86_64-linux" || system == "aarch64-darwin") {
  # Builds SurrealDB from the 4.0.1 pins np prescribes
  # (`surrealdb_package` in np's `surface/database/surreal/mod.rs`)
  # and runs it, so a change to the tarball layout or the Linux
  # loader fails here.
  surrealdb =
    let
      surrealdb = tools.surrealdb {
        inherit pkgs;
        version = "4.0.1";
        sources = {
          aarch64-darwin = {
            url = "https://github.com/surrealdb/surrealdb/releases/download/v4.0.1/surreal-v4.0.1.darwin-arm64.tgz";
            sha256 = "sha256-gu+dqVjMzL8Tp9hXQgjb7sLr9PhzKlECRsjXPvbjlH0=";
          };
          x86_64-linux = {
            url = "https://github.com/surrealdb/surrealdb/releases/download/v4.0.1/surreal-v4.0.1.linux-amd64.tgz";
            sha256 = "sha256-nZ0mMTvz8a7/0Gbe+Uk5MseQU/ybyo8bOfg9UR9lV30=";
          };
        };
      };
    in
    pkgs.runCommand "surrealdb" { } ''
      export HOME=$TMPDIR
      version=$(${surrealdb}/bin/surreal version)
      case "$version" in
        4.0.1*) ;;
        *) echo "surreal version printed: $version" >&2; exit 1 ;;
      esac
      touch $out
    '';

  # Builds the Supabase CLI from the 3.2.0 pins np prescribes
  # (`supabase_package` in np's `surface/database/postgres/mod.rs`)
  # and runs it, so a change to the tarball layout fails here.
  supabase =
    let
      supabase = tools.supabase {
        inherit pkgs;
        version = "3.2.0";
        sources = {
          aarch64-darwin = {
            url = "https://github.com/supabase/cli/releases/download/v3.2.0/supabase_darwin_arm64.tar.gz";
            sha256 = "sha256-yeJ82vhI8haHnfCjVPypbH5awNFSfZNLcw7GK6NIuG0=";
          };
          x86_64-linux = {
            url = "https://github.com/supabase/cli/releases/download/v3.2.0/supabase_linux_amd64.tar.gz";
            sha256 = "sha256-+4ixdagXVjUFvgLGCHIGC8uNXIaaGqVlbq6whdSi8eQ=";
          };
        };
      };
    in
    pkgs.runCommand "supabase" { } ''
      export HOME=$TMPDIR
      version=$(${supabase}/bin/supabase --version)
      [ "$version" = "3.2.0" ] || { echo "supabase --version printed: $version" >&2; exit 1; }
      touch $out
    '';

  # An Odin tool (`odin/hello`) built by `lib.odin.cli`: it runs, with a
  # thread and the C library's maths linked in, and on Linux its release
  # target passes the inspector a release runs, so it needs nothing from Nix.
  # On macOS the inspector's tools are the system's, outside this sandbox.
  odin =
    let
      hello = forge.odin.cli {
        inherit pkgs system;
        root = ./.;
        name = "hello";
      };
      target = builtins.head (builtins.attrNames hello.release.targets);
      inspect = forge.release.inspect { inherit pkgs; };
    in
    pkgs.runCommand "odin" { } ''
      ${pkgs.lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
        ${inspect}/bin/forge-release-inspect ${target} ${hello.release.targets.${target}} hello cli
      ''}
      printed=$(${hello.package}/bin/hello one two)
      [ "$printed" = "$(printf 'root 9\narguments 2')" ] || { echo "hello printed: $printed" >&2; exit 1; }
      touch $out
    '';

  # A forwarding image's server (`lib/image/forward.nix`) run
  # against a stand-in upstream (`image-forward.sh`): the
  # forward's header rules, and the site still served beside it.
  image-forward =
    let
      port = 18471;
      upstreamPort = 18472;
      site = pkgs.runCommand "forward-check-site" { } ''
        mkdir -p $out/assets
        echo '<!doctype html><title>forward check page</title>' > $out/index.html
        echo 'export {};' > $out/assets/app.js
      '';
      server = import ../lib/image/forward.nix {
        inherit pkgs port;
        name = "forward-check";
        root = site;
        forward."/v1/" = "http://127.0.0.1:${toString upstreamPort}";
        fallback = true;
        immutable = true;
        precompressed = false;
      };
    in
    pkgs.runCommand "image-forward"
      {
        nativeBuildInputs = [
          pkgs.curl
          pkgs.jq
          pkgs.python3
        ];
      }
      ''
        bash ${./image-forward.sh} ${pkgs.caddy}/bin/caddy ${server.config} \
          ${./upstream.py} ${toString port} ${toString upstreamPort}
        touch $out
      '';

  # `release.yml`'s route table against its outputs, its caller
  # jobs and the per-piece workflows (`release-routes.sh`):
  # GitHub drops a route `plan` writes but nothing declares and
  # calls, without an error.
  release-routes =
    pkgs.runCommand "release-routes"
      {
        nativeBuildInputs = [
          pkgs.yq-go
          pkgs.jq
        ];
      }
      ''
        bash ${./release-routes.sh} ${../.github}
        touch $out
      '';
}
