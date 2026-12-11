# `lib.rust.library`: a library crate's recipe.
{
  crateManifest,
  pieceArgs,
  isDesktop,
  ...
}:
# A library crate: built, with nothing to install or release. A desktop
# app is refused.
{ workspace, crate }:
let
  manifest = crateManifest workspace crate;
in
if isDesktop manifest then
  throw "forge rust.library: ${manifest.path} has `[package.metadata.np.desktop]`, so ${crate} is a desktop app, not a library: build it with `rust.desktop`, as np does for a crate with that key"
else
  {
    package = workspace.craneLib.buildPackage (
      pieceArgs workspace crate manifest
      // {
        # A library has nothing to install: the build compiles it and leaves
        # `$out` empty.
        installPhaseCommand = "mkdir -p $out";
      }
    );
  }
