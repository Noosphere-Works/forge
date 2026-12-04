## Summary

forge no longer builds licence notices. A CLI's package and release archives
stay install prefixes (`bin/<cli>`, declared files, generated completions and
man page) without `share/licenses/<cli>/`, and a dependency with no licence
text no longer fails a build. A `files` entry is now just its source.

## Changes

- `lib.rust.notices`, `release.notices.<target>`, the
  `[workspace.metadata.np] license-texts` table and every
  `share/licenses/<cli>/` output are removed.
- `rust.cli`'s `files` entries are `files.<target>."<path>" = <source>;`; the
  `{ source; notices; }` form is refused.
- The release inspector drops its notices rule and its `kind` argument:
  `inspect <target> <prefix> <piece>`.
- forge holds no Python: the notices walker and the inspector's Python
  fixtures are removed, with the checks that used them.

## Validation

- `nix flake check` passes on `aarch64-darwin` (13 checks), and
  `checks.{x86_64-linux,aarch64-darwin}.rust-release-targets` evaluate.

## Previous Release

v0.1.17
