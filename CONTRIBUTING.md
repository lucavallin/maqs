# Contributing

[`README.md`](README.md) explains what this repository does. Its [*Building & testing*](README.md#building--testing), [*Build a region locally*](README.md#build-a-region-locally) and [*Linting, formatting & checks*](README.md#linting-formatting--checks) sections list the everyday commands, each with a comment; [`docs/architecture.md`](docs/architecture.md#pipeline-pipeline) lists every `maqs` command and its options.

## Pipeline

Install the pinned tools and build the `test` region, which runs every layer in a few minutes. uv itself must be the version `pipeline/pyproject.toml` pins (`required-version`; `uv self update <version>` installs it):

```sh
pipeline/bootstrap.sh            # versatiles, pmtiles, osmium-tool, tippecanoe (macOS or Ubuntu 24.04)
cd pipeline && uv sync
uv run maqs build --region test  # outputs in dist/test/ at the repository root
uv run pytest -q                 # unit tests, no network
uv run ruff check . && uv run ruff format --check .
```

A new region is one entry in `config/regions.yaml`, which `uv run maqs propose --extract <Geofabrik extract>` writes for you to look over (ADR 0048); the release workflow downloads every Geofabrik extract it names, so no workflow edit is needed (ADR 0020). A new map provider or trail source needs an ADR in `docs/decisions.md` first.

## Swift package

```sh
swift build -Xswiftc -warnings-as-errors
swift test -Xswiftc -warnings-as-errors   # macOS; reads the committed fixtures, no network, no Python
xcodebuild -scheme Maqs-Package -destination 'platform=iOS Simulator,name=iPhone 17' -skipPackagePluginValidation -collect-test-diagnostics never SWIFT_TREAT_WARNINGS_AS_ERRORS=YES test
```

Any installed simulator works for the last command (`xcrun simctl list devices available`). The scheme is `Maqs-Package` because the package has several library products (with one it would be `Maqs`); `xcodebuild -list` shows which. Swift Testing also prints an XCTest summary that says "Executed 0 tests"; the real counts are on the `Test run with N tests` lines, one per test target (`MaqsUITests`, `MaqsTerrainTests`, `MaqsPMTilesTests`, `MaqsDataTests`, `MaqsCoreTests`). The tests that draw a map run only on the simulator. Without `-collect-test-diagnostics never`, a test that times out costs about ten more minutes of diagnostics. The README's [*Demo app*](README.md#demo-app) section has the command that builds the demo app, which CI builds too.

The tests read the `test` region's outputs from `Tests/MaqsTestSupport/Fixtures/`. When the pipeline's outputs or `config/sources.json` change, regenerate them with `scripts/update-fixtures.sh`, which needs the pipeline tools and takes a few minutes, and commit the result. The script fails when the fixtures exceed 8 MB, and so does `swift.yml`. Never edit a fixture by hand.

## Updating MapLibre

MapLibre Native is the package's one dependency, linked by `MaqsUI` on iOS. `Package.swift` allows 7.1.x. Before the range takes a newer minor version, do the check its comment names; a new major version needs an ADR first. When `Package.resolved` moves MapLibre, by a Dependabot pull request or `swift package update maplibre-gl-native-distribution`, the same change:

1. Reads MapLibre's iOS release notes for every version in between.
2. Resolves the demo's `Package.resolved` again, as the README's [*Building & testing*](README.md#building--testing) says; `swift.yml` fails while the two pins differ.
3. Checks the privacy manifests. `find .build/artifacts -name PrivacyInfo.xcprivacy` lists one per slice of the XCFramework (`ios-arm64` and `ios-arm64_x86_64-simulator` at 7.1.0). Run `plutil -lint` on each, and compare `plutil -convert json -o - <file>` with what ADR 0017 records for the previous version.
4. Checks the signature: `find .build/artifacts/maplibre-gl-native-distribution -name _CodeSignature` lists a `_CodeSignature` folder when the XCFramework or a slice is signed (7.1.0 has neither). SwiftPM checks the downloaded zip against the checksum in `.build/checkouts/maplibre-gl-native-distribution/Package.swift`.
5. Checks which tiles MapLibre cuts for a view: `MapMarkerTilesTests` on the iOS Simulator compares them with the ones `MarkerTile` works out for itself. If they differ, the order of overlapping markers can be wrong by a tile's border: correct `MarkerOrder.swift`, whose maths repeats MapLibre's, and [ADR 0042](docs/decisions.md).
6. Runs the iOS Simulator tests (above) and builds the demo app and runs its unit tests ([*Demo app*](README.md#demo-app)).
7. Records the new version, its privacy manifest, its signature and its checksum in a dated amendment to ADR 0017.

## Pull requests

Every change ships with its tests. Documentation that the change makes wrong is updated in the same pull request, and a decision that is expensive to reverse gets an ADR. The pull request template lists the checks to run first; `main` takes a pull request once CI's required checks pass ([`README.md`](README.md#branch-protection--pr-policy-github-settings)). Commit messages follow `type(scope): summary`, for example `fix(core): reject a manifest with a foreign host`.
