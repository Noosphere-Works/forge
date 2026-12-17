{
  description = "forge: np's project recipes for Nix";

  # `lib` builds with the `pkgs` its caller passes. It uses forge's own crane,
  # fenix and bunix, so a project declares none of them; nixpkgs here serves
  # the checks and the formatter. fenix keeps its own nixpkgs, so its
  # toolchain paths are the ones nix-community.cachix.org serves prebuilt.
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    crane.url = "github:ipetkov/crane";
    fenix.url = "github:nix-community/fenix";
    bunix = {
      url = "github:noosphere-works/bunix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };
  };

  outputs =
    inputs@{ flake-parts, ... }:
    let
      lib = import ./lib { inherit inputs; };
      piece = (builtins.fromTOML (builtins.readFile ./piece/forge/piece.toml)).package;
    in
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];

      flake.lib = lib;

      perSystem =
        { pkgs, system, ... }:
        let
          inherit (lib) tools;
        in
        {
          checks = pkgs.lib.optionalAttrs (system == "x86_64-linux" || system == "aarch64-darwin") {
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

            # A forwarding image's server (`lib/image-forward.nix`) run
            # against a stand-in upstream (`check/image-forward.sh`): the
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
                server = import ./lib/image-forward.nix {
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
                  bash ${./check/image-forward.sh} ${pkgs.caddy}/bin/caddy ${server.config} \
                    ${./check/upstream.py} ${toString port} ${toString upstreamPort}
                  touch $out
                '';

            # `release.yml`'s route table against its outputs, its caller
            # jobs and the per-piece workflows (`.github/release-routes.sh`):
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
                  bash ${./.github/release-routes.sh} ${./.github}
                  touch $out
                '';
          };

          formatter = pkgs.nixfmt;

          # The release build gate. forge's product is `flake.lib`; this
          # package installs nothing. `npRelease` lists no archives: a
          # release publishes the note alone.
          packages.${piece.name} = pkgs.runCommand "${piece.name}-${piece.version}" { } "mkdir -p $out";
          legacyPackages.npRelease.${piece.name}.targets = { };
        };
    };
}
