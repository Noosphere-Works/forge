# The release targets: every one forge knows, each build system's own,
# and the targets a piece releases.
{ manifestValue }:
{
  # Every release target forge knows, and each build system's own target,
  # whose files `package` takes.
  knownTargets = [
    "darwin-aarch64"
    "darwin-x86_64"
    "linux-x86_64"
    "windows-x86_64"
  ];
  nativeTargets = {
    x86_64-linux = "linux-x86_64";
    aarch64-darwin = "darwin-aarch64";
  };
  # The release targets of a piece, from `offered` (what this build system
  # builds, by target name): the `targets` argument, else the manifest's
  # `[package.metadata.np] targets`, else every one offered. Each name must
  # be one of `known`; a name this system does not build is left out.
  selectTargets =
    {
      lib,
      recipe,
      known,
      offered,
      targets,
      manifest,
    }:
    let
      unknown = builtins.filter (name: !(builtins.elem name known)) targets;
      declared = manifest.toml.package.metadata.np.targets or null;
      # The argument wins over the manifest's declaration.
      chosen =
        if targets != null then
          if unknown != [ ] then
            throw "${recipe}: unknown release target: ${builtins.concatStringsSep ", " unknown}; the targets are ${builtins.concatStringsSep ", " known}"
          else
            targets
        else if declared == null then
          null
        else
          manifestValue { inherit recipe manifest; } "`[package.metadata.np] targets`" (
            value:
            builtins.isList value
            && builtins.all (name: builtins.isString name && builtins.elem name known) value
          ) declared;
    in
    if chosen == null then
      offered
    else
      lib.getAttrs (builtins.filter (name: offered ? ${name}) chosen) offered;
}
