# `lib.rust.backend`: a server crate's recipe.
{
  crateManifest,
  pieceArgs,
  isDesktop,
  desktopRecipe,
  ...
}:
# A server crate: built, released by no target. A desktop app is refused.
{ workspace, crate }:
let
  manifest = crateManifest workspace crate;
in
if isDesktop manifest then
  throw "forge rust.backend: ${manifest.path} has `[package.metadata.np.desktop]`, so ${crate} is a desktop app, not a backend: ${desktopRecipe manifest}"
else
  {
    package = workspace.craneLib.buildPackage (pieceArgs workspace crate manifest);
  }
