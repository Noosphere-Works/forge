# Reading a crate's own `Cargo.toml`: the manifest, the crate's build
# arguments, a value a recipe needs from it, and a desktop app's engine.
{
  # A crate's `Cargo.toml`: its path in the workspace, and its contents read
  # at evaluation time.
  crateManifest =
    workspace: crate:
    let
      path = "${workspace.crateDir}/${crate}/Cargo.toml";
    in
    {
      inherit path;
      toml = builtins.fromTOML (builtins.readFile (workspace.root + "/${path}"));
    };

  # A crate's own build arguments: `--package <crate>` from the whole
  # workspace source with the workspace's shared dependency artifacts.
  pieceArgs =
    workspace: crate: manifest:
    let
      version = manifest.toml.package.version or null;
    in
    workspace.commonArgs
    // {
      inherit (workspace) cargoArtifacts;
      pname = crate;
      # The crate's own version, read at evaluation time; `0.0.0` when it
      # inherits the workspace's.
      version = if builtins.isString version then version else "0.0.0";
      cargoExtraArgs = "--locked --package ${crate}";
    };
  # A value `recipe` needs from a crate's own `Cargo.toml` (`manifest`):
  # `value`, read at `key` (as a message names it), when `usable` holds for
  # it; otherwise evaluation stops with the recipe's one message, naming the
  # key. np is the validator of what a manifest declares: `np doctor`
  # reports every declaration np refuses, and `np release` refuses it
  # before anything builds. So forge judges only whether it can build with
  # what it reads, and says no more than which key it could not use.
  manifestValue =
    { recipe, manifest }:
    key: usable: value:
    if usable value then
      value
    else
      throw "${recipe}: ${key} in ${manifest.path} is missing or not one forge can build with; `np doctor` names what it must be";

  # A desktop app's engine, from `engine` in its
  # `[package.metadata.np.desktop]` table: `"bevy"`, or `"gpui"` for
  # anything else, an absent key included (np's doctor reports an unknown
  # value).
  engineOf =
    toml:
    let
      declaration = toml.package.metadata.np.desktop or null;
    in
    if builtins.isAttrs declaration && (declaration.engine or "gpui") == "bevy" then "bevy" else "gpui";
}
