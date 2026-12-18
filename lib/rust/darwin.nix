# The Darwin recipe, as attributes to merge into a derivation's arguments:
# in each of `binaries` (paths relative to `$out`) the store's libiconv is
# relinked to macOS's own, the build fails if one still links a Nix store
# library, and `autoSignDarwinBinariesHook` re-signs them after the
# relink. The attributes replace `nativeBuildInputs` and `postFixup`.
{ pkgs, binaries }:
{
  nativeBuildInputs = [ pkgs.darwin.autoSignDarwinBinariesHook ];
  postFixup = builtins.concatStringsSep "" (
    map (binary: ''
      for library in $(otool -L "$out/${binary}" | awk '/\/nix\/store\/.*\/libiconv/ { print $1 }'); do
        install_name_tool -change "$library" /usr/lib/libiconv.2.dylib "$out/${binary}"
      done

      if otool -L "$out/${binary}" | tail -n +2 | grep -q /nix/store/; then
        echo "$out/${binary} still links a Nix store library:" >&2
        otool -L "$out/${binary}" >&2
        exit 1
      fi
    '') binaries
  );
}
