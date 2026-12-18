# `lib.rust.library`: a library crate's recipe.
{
  crateManifest,
  pieceArgs,
  ...
}:
# A library crate: built, with nothing to install or release.
{ workspace, crate }:
{
  package = workspace.craneLib.buildPackage (
    pieceArgs workspace crate (crateManifest workspace crate)
    // {
      # A library has nothing to install: the build compiles it and leaves
      # `$out` empty.
      installPhaseCommand = "mkdir -p $out";
    }
  );
}
