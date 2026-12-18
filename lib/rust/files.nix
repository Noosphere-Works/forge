# A piece's declared files: the shell function that places one, and their
# check at evaluation.
{ knownTargets }:
let
  # A path with an empty, `.` or `..` component, or none at all.
  badPath =
    lib: path:
    builtins.any (
      component:
      builtins.elem component [
        ""
        "."
        ".."
      ]
    ) (lib.splitString "/" path);
in
{
  # The shell function `place <path> <source>` that copies a declared file
  # to `<base>/<path>`: copies dereference links and keep the executable
  # bit; a path already written is refused, as is a path under a file.
  placeFunction =
    {
      recipe,
      target,
      base,
    }:
    ''
      place() {
        dest="${base}/$1"
        if [ -e "$dest" ] || [ -L "$dest" ]; then
          echo "${recipe}: ${target} \"$1\" is a path the build already wrote" >&2
          exit 1
        fi
        parent=''${dest%/*}
        while [ "$parent" != "${base}" ]; do
          if [ -e "$parent" ] && [ ! -d "$parent" ]; then
            echo "${recipe}: ${target} \"$1\" lies under the file ''${parent#"${base}/"}" >&2
            exit 1
          fi
          parent=''${parent%/*}
        done
        mkdir -p "''${dest%/*}"
        cp -RL "$2" "$dest"
        chmod -R u+w "$dest"
      }

    '';

  # `files` checked at evaluation, for every target it names: each name one
  # of `known`, each entry a source (a path, a string or a derivation) at
  # a relative path with no empty, `.` or `..` component, and on, under or
  # above no other declared path of that target nor one forge writes there
  # (`owned target`). It returns `true`, or stops evaluation naming what is
  # wrong.
  checkFiles =
    {
      lib,
      files,
      owned,
      where,
      known ? knownTargets,
    }:
    let
      unknown = builtins.filter (name: !(builtins.elem name known)) (builtins.attrNames files);
      # `a` is `b`, lies under it, or lies above it.
      overlaps = a: b: a == b || lib.hasPrefix "${b}/" a || lib.hasPrefix "${a}/" b;
      checkEntry =
        target: path: source:
        let
          at = "${where}: ${target} \"${path}\"";
        in
        if badPath lib path then
          throw "${at}: the path must be relative, with no empty, `.` or `..` component"
        else if !(builtins.isPath source || builtins.isString source || lib.isDerivation source) then
          throw "${at}: an entry is its source: a path, a string or a derivation"
        else
          true;
      checkTarget =
        target: entries:
        let
          paths = builtins.attrNames entries;
          ownedClashes = builtins.concatMap (
            path:
            map (own: "\"${path}\" and forge's \"${own}\"") (builtins.filter (overlaps path) (owned target))
          ) paths;
          # Each pair once: a path against the paths after it.
          declaredClashes = builtins.concatLists (
            lib.imap0 (
              i: path:
              map (other: "\"${path}\" and \"${other}\"") (
                builtins.filter (overlaps path) (lib.drop (i + 1) paths)
              )
            ) paths
          );
          clashes = ownedClashes ++ declaredClashes;
        in
        if !builtins.isAttrs entries then
          throw "${where}: ${target} must be an attribute set of archive paths"
        else if !builtins.all (path: checkEntry target path entries.${path}) paths then
          false
        else if clashes != [ ] then
          throw "${where}: ${target}: ${builtins.concatStringsSep "; " clashes}: a declared path may not lie on, under or above another declared path or one forge writes"
        else
          true;
    in
    if !builtins.isAttrs files then
      throw "${where}: must be an attribute set keyed by release target"
    else if unknown != [ ] then
      throw "${where}: unknown release target ${builtins.concatStringsSep ", " unknown}; the targets are ${builtins.concatStringsSep ", " known}"
    else
      builtins.all (target: checkTarget target files.${target}) (builtins.attrNames files);

}
