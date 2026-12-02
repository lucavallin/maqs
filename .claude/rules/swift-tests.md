---
paths:
  - "Tests/**"
---

# Swift tests

How the package's Swift Testing targets are laid out and where they bite.

## Rules

- One Swift Testing target per module (`MaqsCoreTests`, `MaqsTerrainTests`, `MaqsDataTests`, `MaqsPMTilesTests`, `MaqsUITests`), files named `Tests/<Module>Tests/<Type>Tests.swift`, `@Suite` and `@Test`; no XCTest [ENFORCED: guard-edit.py S16].
- What the Swift tests cover: manifest and schema parsing (valid, each invalid case, unknown versions), the compatibility rule, the PMTiles reader against fixtures (valid, truncated, corrupt), terrarium decoding with known values, bilinear sampling, profile corrections, SQLite queries against `test`-region fixtures, download verification (bad checksum rejected, atomic install), style assembly online and offline, tile routing and the pause, attribution correctness; on the simulator, the map itself (no request inside the installed `test` region, content after a style load, taps, camera, the attribution view).
- Test pure domain logic near-totally, with boundary values and invalid input; every schema with valid input and each invalid case on its own; every state a UI component can be in, asserting on accessible roles and labels; a multi-step job such as a download step by step, with failure and retry (a failure at step N does not redo steps 1 to N-1, and a permanently failed job leaves a visible failed state with a reason). Coverage is a weak signal, never a target.
- `Tests/MaqsTestSupport` is a test-only library target (not a product; depends on `MaqsPMTiles` only): fixture URLs, `StubServer` (a `URLProtocol` stub) and `StubGate`, temporary directories, and `PMTilesWriter` for small test archives. `Tests/MaqsTestSupport/Fixtures/` holds the `test` region's data files and the `data-ci` manifest, committed and capped at 8 MB by `swift.yml` (ADR 0014); `test/terrain-golden.json` (tile ids, tile SHA-256s and elevations from the pipeline's reader and sampler, ADR 0015) and `test/data-golden.json` (polyline decodes and corner scores from the pipeline's decoder and `score_way`, ADR 0016) are the references. All of it is generated: regenerate, never edit (skill `/update-fixtures`).

## Traps

- **Swift Testing runs suites in parallel.** Every stub route lives in its own `StubServer`, whose id travels in a request header; never register a stub in a global. `MaqsUI`'s tile gateway and MapLibre's session are process-wide, so every suite that touches them is nested in the serialized `SharedGatewaySuite` (extend it from the suite's own file).
- **Exit tests (`#expect(processExitsWith:)`) are unavailable on the iOS Simulator.** Keep them under `#if os(macOS)`; that is why the simulator's `MaqsCoreTests` count is lower than `swift test`'s. `MaqsUITests` goes the other way: its map suites exist only on the simulator.
- **On the simulator OSLogStore shows a line about 5 s after it was logged**, the likely cause (unverified) of two `TerrainConfigurationTests` log flakes when they polled it for 5 s. Log tests read an internal sink instead, never the store: `GatewayState.resetForTesting(now:logSink:)` in `MaqsUI`, the `logSink` of `Terrain` and `OnlineTileProvider` in `MaqsTerrain`.
- **Swift Testing's `.timeLimit` cancels only the test's own task.** A polling loop (`Task.yield`) without `Task.checkCancellation()` hangs the whole run instead of failing the test.
- **A test that races a `StubResponse` delay against its own next step can fail on CI and pass locally.** CI's `swift test` (Xcode 26.6) runs every test target in one process, so busy tests such as the terrain ones can keep Swift's cooperative thread pool from a test's next line for seconds while the stub's timer keeps running: on 2026-10-28 delays of 0.3 to 5 s ran out first. Locally, Xcode 27's default build system gives each target its own process. Hold the response with a `StubGate` (MaqsTestSupport), wait on observable state, and release the gate in a `defer`; a regression then hangs until the job's timeout instead of failing a named test. To reproduce such a failure: `swift test --build-system native --scratch-path <scratch dir>`, which builds the one bundle CI runs, with `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`, which shrinks the pool to one thread.
