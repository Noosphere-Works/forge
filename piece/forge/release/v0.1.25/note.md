## Summary

A desktop app's window on `x86_64-linux` now draws on the host's GPU,
with Mesa's lavapipe as the fallback, while tests that draw get lavapipe
alone through the new `window.testEnvironment`, so they run the same CPU
driver on every host. A flake check now fails when `release.yml`'s route
table and its outputs, caller jobs and per-piece workflows disagree.

## Changes

- Recipes (`x86_64-linux`; both values are `{ }` on `aarch64-darwin`):
  - `window.runEnvironment`, for the windows people run (`np up`,
    `cargo run`): `VK_DRIVER_FILES` names a directory of nixpkgs' Mesa
    Vulkan driver manifests, every one but PowerVR's, then the host's
    `/run/opengl-driver/share/vulkan/icd.d` (NixOS's, such as NVIDIA's).
    A window draws on the host's GPU, and on lavapipe where there is
    none. PowerVR's driver is left out: on a machine without its device it
    fails device enumeration and the loader logs an error.
  - New `window.testEnvironment`, for test runs alone: `VK_DRIVER_FILES`
    is lavapipe's manifest alone
    (`share/vulkan/icd.d/lvp_icd.<cpu>.json`, as nixpkgs'
    `mesa.llvmpipeHook` names it), so the loader tries no other driver.
  - Each `window.engines.<engine>` set carries `testEnvironment` beside
    `runEnvironment`.
  - Either value is an environment variable, so it also reaches the
    programs a window process or a test starts: the Vulkan loader takes
    its driver list only from the environment or from paths every Vulkan
    program reads.
- Release checks:
  - The flake check `release-routes` (`.github/release-routes.sh`, yq-go
    and jq) checks every route in `plan`'s table: `plan` declares its
    output, `release.yml` has a caller job for it, and
    `release-piece-<route>.yml` holds exactly `build`, the route's jobs and
    `publish`. In reverse, every `plan` output but `releases`, every job
    but `plan` and every `release-piece-*.yml` must be a route. GitHub
    drops a route nothing declares and calls without an error, so such a
    piece would go unreleased in a green run. `check.yml`'s
    `nix flake check` runs it.
  - The release jobs themselves are unchanged; only a comment in
    `release.yml` changed.
- README and CONTRIBUTING: which `VK_DRIVER_FILES` goes where, and the
  route check.

## Upgrading

- Projects take the recipes when their forge input moves:
  `np nix flake update forge`.
- A project whose tests draw passes `window.testEnvironment` to its test
  runs alone, as it passes `window.runEnvironment` to window processes.
- Projects take the release stub when `np check --fix` moves it to
  `@v0.1.25`. Its jobs are as in v0.1.24.

## Validation

- forge's `check` workflow (`nix flake check`, the new `release-routes`
  included) ran green on `main` at each of the three commits.

## Previous Release

v0.1.24
