# `lib.rust.backend`: a server crate's recipe.
{
  crateManifest,
  pieceArgs,
  ...
}:
# A server crate: built, released by no target.
{ workspace, crate }:
{
  package = workspace.craneLib.buildPackage (
    pieceArgs workspace crate (crateManifest workspace crate)
  );
}
