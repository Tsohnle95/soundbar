# Soundbar agent notes

Follow the [repository instructions](../AGENTS.md) and the shared [execution protocol](../docs/agent-execution.md). This file contains Soundbar-specific routing and safety notes only.

## Start here

- [Architecture](docs/architecture.md) owns Soundbar's component boundaries, contracts, state, lifecycle, and test map.
- [README](README.md) owns user setup/use guidance, developer run modes, package commands, app packaging, and System Audio permission steps.
- The SwiftPM manifest, source, tests, root `Makefile`, and CI workflow are authoritative for package/platform configuration, implementation, behavior, and commands.

For package-local compile and unit-test checks, run `swift build` and `swift test` from this directory. The root `make build` and `make test` commands cover both independent packages.

## Soundbar-specific safety

`scripts/build-app.sh` removes and recreates `Soundbar.app` before packaging. Run it only when replacing that bundle is intended; ordinary source validation does not require it. Use the shared protocol for all other execution, Git, planning, and validation decisions.
