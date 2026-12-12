## Summary

A release run now reads piece by piece. Every release job is named
`<piece> · <target> · <steps>`, its steps as four emoji: 🏗️ build or
compile, 📦 package, 🏁 start and 📢 publish. Each piece runs only its own
jobs, so no skipped job with an unevaluated `${{ … }}` name appears inside
a piece.

## Changes

- Job names:
  - Every per-piece job is `<piece> · <target> · <steps>`; `build` and
    `publish`, which serve the whole piece, are `<piece> · 🏗️` and
    `<piece> · 📢`.
  - `plan` writes a `label` per target, the steps its `binary` job takes:
    `📦` for a target whose `.exe` the Windows job compiled, `🏗️📦🏁` for a
    desktop app's `darwin-aarch64` bundle, `🏗️📦` for every other target.
- Routing:
  - `plan` routes each piece, by its targets, Windows compiles and starts,
    to the per-piece workflow holding exactly its jobs:
    `release-piece-note.yml` (`build`, `publish`) for a piece with no
    targets, `release-piece-targets.yml` (adds `binary`),
    `release-piece-started.yml` (adds `start`) or
    `release-piece-windows.yml` (adds `windows`). `release-piece.yml` is
    gone.
  - `release.yml` calls each workflow from one job, a matrix over the
    pieces routed there with a literal name (`pieces with no targets`,
    `pieces with targets`, `pieces with targets to start`,
    `pieces with a Windows compile`); GitHub adds each piece's tag to it.
    A workflow no piece is routed to shows one plain skipped row.
  - `plan` refuses a piece whose route does not exist or whose workflow
    does not hold exactly its jobs, naming the workflow that would fit.
  - With no skipped jobs, each job simply waits for its needs to succeed.
- Shared steps:
  - The job steps live once, unchanged, in composite actions under
    `.github/actions/` (`release-build`, `release-windows`,
    `release-binary`, `release-start`, `release-publish`, and `release-nix`
    shared by build and binary). Each job checks them out from forge at
    `job.workflow_sha`, the commit of the workflow that defines it, into
    `.forge-release`, so the steps follow the tag a project pins.
  - Runners, permissions and secrets are unchanged; secrets reach the
    actions as inputs.
- README and CONTRIBUTING: the routed workflows and the composite actions.

## Upgrading

- Projects take the release jobs when `np check --fix` moves their release
  stub to `@v0.1.24`. Nothing else changes: the recipes, the inputs, the
  secrets and the runner variables are as in v0.1.23.

## Validation

- The Bevy fixture released a game, a CLI tool and a gpui panel green on
  forge `main`, every job on a Blacksmith runner. Each piece ran only its
  own jobs: the game through `release-piece-windows.yml`, the tool
  through `release-piece-targets.yml`, the panel through
  `release-piece-started.yml`; the one skipped row was
  `pieces with no targets`.
- `plan`'s script, run locally with a stand-in `nix`, routed all four
  kinds of piece, and refused a piece routed to a workflow that does not
  exist, a piece routed to a workflow lacking its `start` job, and a piece
  with a Windows compile but no start, which no workflow holds.

## Previous Release

v0.1.23
