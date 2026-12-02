---
description: Regenerate the committed test fixtures, the golden files and the bundled sources.json from the pipeline. Use after a pipeline change alters the test region's outputs, after config/sources.json changes, or when a golden file must be rewritten. The full rebuild downloads from Geofabrik and VersaTiles, so it runs only when the user asks.
disable-model-invocation: true
---

# Regenerate fixtures and goldens

Everything under `Tests/MaqsTestSupport/Fixtures/` and the bundled `Sources/MaqsCore/Resources/sources.json` is generated; the edit guard refuses hand edits. Pick the narrowest script:

| Need | Script | Network |
|---|---|---|
| only `Fixtures/test/data-golden.json` | `scripts/update-data-golden.sh` | none (needs uv) |
| only `Fixtures/test/terrain-golden.json` | `scripts/update-terrain-golden.sh` | none (needs uv) |
| test-region outputs, the `data-ci` manifest, the bundled `sources.json` and both goldens | `scripts/update-fixtures.sh` | the Geofabrik extract once (cached in `.cache/`) and VersaTiles range requests |

1. Say which script you will run and, for `update-fixtures.sh`, that it spends the providers' goodwill once; never re-run it for fun.
2. Run it from the repository root. `update-fixtures.sh` rebuilds the `test` region and the base packs, copies the test region's data files and the `data-ci` manifest into the fixtures and `config/sources.json` into the package, then runs both golden scripts. It fails when the fixtures exceed 8 MB (ADR 0014): then shrink the `test` region's output, never raise the cap.
3. Check: `swift test -Xswiftc -warnings-as-errors` (the golden comparisons and fixture tests), `cd pipeline && uv run pytest` (the pipeline's golden checks compare floats within 1e-9 because macOS and glibc differ in the last digits), and `cmp config/sources.json Sources/MaqsCore/Resources/sources.json`.
4. Commit the regenerated files on their own, with a body that says which script produced them and why.
