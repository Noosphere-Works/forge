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
        {
          checks = import ./check {
            inherit pkgs system;
            forge = lib;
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
