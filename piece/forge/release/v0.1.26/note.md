## Summary

A gpui app can now be built for the web, its build failing when its
module grows past the size the app declares, and a static web image can
forward path prefixes such as `/v1/` to other Fly apps over the private
network. The gpui recipe is renamed `rust.gpui`, and forge leaves the
validation of a manifest's declarations to np.

## Changes

- Recipes:
  - New: a gpui app's web build. When its `Cargo.toml` declares
    `[package.metadata.np.web] limit` (bytes, brotli at quality 11), the
    crate's library is built as a `cdylib` for `wasm32-unknown-unknown` on
    stable Rust, bound by the `wasm-bindgen` CLI `Cargo.lock` locks, and set
    in the crate's `web/index.html` with gpui-kit's icons under
    `assets/icons` and brotli and gzip copies of the module and its glue
    (no `wasm-opt`). Every build writes the module's sizes to `size.json`;
    a brotli size over the limit fails it. Without the key nothing changes.
  - Breaking: `lib.rust.desktop` is now `lib.rust.gpui`, with no alias,
    beside `lib.rust.bevy`. A gpui app's bundle, Linux prefix and web
    build are new derivations, since their scripts carry the recipe's
    name. np binds a gpui app's piece to `rust.gpui`.
  - forge no longer refuses declarations itself (its lists of refused
    keys, its kind checks, its rules for targets, generate, title,
    identifier and a web limit): np's doctor and release refuse them
    before anything builds. A recipe stops only when a value it needs is
    missing or unbuildable, naming the key and pointing at `np doctor`.
- Images: `lib.image` takes `forward` for the `web` and `bevy-web` kinds,
  path prefixes mapped to `http://<host>:<port>` upstreams. Such an image
  runs Caddy in place of static-web-server and passes each request under a
  prefix with its headers as they arrive: `Origin` and `Sec-Fetch-*`
  untouched, each `Set-Cookie` its own field, redirects passed rather than
  followed, the upstream's `Cache-Control` kept. An image without
  `forward` is the same derivation as before.
- Layout (no derivation changes beyond the rename): `lib/image/` and
  `lib/release/` are directories; `lib/rust/` keeps the workspace in
  `default.nix`, its shared helpers in files named for their concern, and
  one directory per desktop engine (`desktop/gpui/` with `web.nix`,
  `desktop/bevy/`); every check and its script lies under `check/`.

## Validation

- `nix flake check` on `aarch64-darwin`: the four checks (surrealdb,
  supabase, image-forward, release-routes).
- The web build against console's noema: 4,157,432 bytes with brotli,
  and a 4,000,000 limit failing the build with its sizes.
- Not verified here: the `x86_64-linux` checks and web build, which CI
  runs.

## Previous Release

v0.1.25
