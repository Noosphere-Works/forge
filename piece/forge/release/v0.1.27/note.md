## Summary

A gpui app's web build can now be served as an image (`gpui-web`), and a
crate the workspace patches with a path keeps its version and sources in
the dependency build.

## Changes

- Images: `lib.image` gains the `gpui-web` kind, the web build that
  `rust.gpui`'s `package` now carries as its `web` attribute when the app
  declares one. static-web-server serves its `client/` with the page as
  the fallback (a client-side address loads it), `Cache-Control: no-cache`
  and nothing immutable, since the build's files keep their names, and
  the brotli and gzip copies to a browser that accepts them. It takes
  `forward` as `web` and `bevy-web` do. An app without a web build is
  refused.
- Recipes: a crate the root `Cargo.toml` patches with a path
  (`[patch.crates-io] <name> = { path = "…" }`) stands in for a registry
  crate at that crate's version. The dependency build set it to 0.0.0 and
  dummied its sources, as it does for workspace members, so a registry
  crate built there that requires it failed to resolve or compile. It now
  keeps its `Cargo.lock` entry and its directory whole.

## Validation

- `nix flake check` on `aarch64-darwin`.
- console's noema web build through this forge (`.#noema.web` on
  `aarch64-darwin`): 4,401,488 bytes with brotli, under its 5,000,000
  limit, with its `wasm-streams` stand-in patched by path; the page it
  built loads and draws in headless Chrome. Its `x86_64-linux` build
  evaluates.
- `lib.image` of kind `gpui-web`, with and without `forward`, evaluates;
  a package without `web` is refused.
- Not verified here: the `x86_64-linux` image build and a deploy.

## Previous Release

v0.1.26
