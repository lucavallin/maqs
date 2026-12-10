## Summary

<!-- What does this PR do and why? -->

## Type of change

- [ ] Feature
- [ ] Bug fix
- [ ] Refactor / cleanup
- [ ] Data / pipeline
- [ ] Docs / CI / tooling

## Verification

- [ ] The package builds and its tests pass: `swift build -Xswiftc -warnings-as-errors` and `swift test -Xswiftc -warnings-as-errors`
- [ ] The map's tests on the iOS Simulator pass, for a change to `MaqsUI` or the demo: `xcodebuild -scheme Maqs-Package -destination 'platform=iOS Simulator,name=iPhone 17' -skipPackagePluginValidation -collect-test-diagnostics never SWIFT_TREAT_WARNINGS_AS_ERRORS=YES test`
- [ ] The pipeline is clean: `cd pipeline && uv run ruff check . && uv run ruff format --check . && uv run pytest -q`
- [ ] Generated files come from their scripts (`scripts/update-fixtures.sh`, `scripts/update-map-assets.sh`), never edited by hand
- [ ] Docs the change makes wrong are updated, and a decision that is expensive to reverse has an ADR in `docs/decisions.md`
