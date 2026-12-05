## Summary

forge no longer provides lint and test checks: `np check` is the only lint
and test gate, and the release workflow the only build gate. A project that
still calls `lib.rust.checks` or `lib.typescript.checks` stops evaluating
when it moves to this release; np 0.1.10 no longer emits them.

## Changes

- `lib.rust.checks` (`build`, `clippy`, `fmt`, `test`) and
  `lib.typescript.checks` (oxlint with types, oxfmt) are removed, with
  `fmtCraneLib` and clippy in the build toolchain; the dev shell's toolchain
  keeps clippy and rustfmt.
- `cargoArtifacts` builds from `commonArgs` without `doCheck`, so each
  project's dependency and toolchain builds rebuild once.
- Before moving to this release, delete the
  `rustChecks = inputs.forge.lib.rust.checks { … };` binding, the
  `# np:check-output` region and any `checks` that only held them from
  `flake.nix` (`np doctor` names them).
- The release inspector is unchanged.

## Validation

- `nix flake check` passes on `aarch64-darwin` (11 checks), and
  `checks.{x86_64-linux,aarch64-darwin}.rust-release-targets` evaluate.

## Previous Release

v0.1.18
