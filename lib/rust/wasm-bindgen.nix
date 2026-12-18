# The `wasm-bindgen` CLI a web build runs (a Bevy app's, or a gpui
# app's that declares one): the version the workspace's `Cargo.lock`
# locks, from the project's own nixpkgs
# (`wasm-bindgen-cli_<major>_<minor>_<patch>`), since the CLI must
# equal the crate exactly. When it cannot be had, a stand-in of the
# same name that prints why and exits 1, so the dev shell still
# evaluates and only the web build fails.
{ pkgs, root }:
let
  lockPath = root + "/Cargo.lock";
  locked =
    if builtins.pathExists lockPath then
      pkgs.lib.unique (
        map (package: package.version) (
          builtins.filter (package: (package.name or null) == "wasm-bindgen") (
            (builtins.fromTOML (builtins.readFile lockPath)).package or [ ]
          )
        )
      )
    else
      null;
  # A nixpkgs attribute that exists and evaluates: a removed
  # version can remain as an alias that throws.
  packaged = name: pkgs ? ${name} && (builtins.tryEval pkgs.${name}).success;
  attribute = version: "wasm-bindgen-cli_" + builtins.replaceStrings [ "." ] [ "_" ] version;
  newest = pkgs.lib.optionalString (packaged "wasm-bindgen-cli") " (its newest is ${pkgs.wasm-bindgen-cli.version})";
  # Its message is also `passthru.refusal`, which `rust.bevy` gives
  # as the release's refusal; passthru leaves the derivation as it was.
  standIn =
    message:
    (pkgs.writeShellScriptBin "wasm-bindgen" ''
      printf '%s\n' ${pkgs.lib.escapeShellArg message} >&2
      exit 1
    '').overrideAttrs
      (previous: {
        passthru = (previous.passthru or { }) // {
          refusal = message;
        };
      });
  version = builtins.head locked;
in
if locked == null then
  standIn "Cargo.lock does not exist yet, so forge cannot tell which wasm-bindgen the web build needs: build once to write it, then re-enter the dev shell."
else if locked == [ ] then
  standIn "Cargo.lock locks no wasm-bindgen, so forge cannot tell which wasm-bindgen CLI the web build needs: a web build needs the wasm-bindgen crate, which Bevy, and gpui's web platform, bring for wasm32-unknown-unknown. Check that Cargo.lock is the workspace's current one, then re-enter the dev shell."
else if builtins.length locked > 1 then
  standIn "Cargo.lock locks several wasm-bindgen versions (${builtins.concatStringsSep ", " locked}), so forge cannot tell which CLI the web build needs, and the CLI must equal the crate exactly. Bring the lock to one version (`cargo tree --invert wasm-bindgen` shows what pulls in each), then re-enter the dev shell."
else if packaged (attribute version) then
  pkgs.${attribute version}
else
  standIn "wasm-bindgen ${version} is what Cargo.lock locks, and this project's nixpkgs does not package that version${newest}. The web build needs the CLI to equal the crate exactly. Update nixpkgs to one that packages ${version} (`np nix flake update nixpkgs`), or move Cargo.lock to a packaged version."
