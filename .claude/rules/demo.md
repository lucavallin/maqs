---
paths:
  - "Examples/MaqsDemo/**"
---

# The demo app

The minimal SwiftUI app in `Examples/MaqsDemo`.

## Rules

- `Examples/MaqsDemo` is a minimal SwiftUI app to eyeball everything (`MaqsDemo.xcodeproj` with a shared scheme, its own `Package.resolved`, sources in the synchronized folder `MaqsDemo/`); not a product. `MaqsDemoTests` is its unit-test target for its own logic (the sight line: what the observer sees, how the line splits, where a bearing leads; the strings it stores for the packs it installs again) and for the strings `RequestedPacks` stores under `requestedPacks` (ADR 0033), hosted in the app so it reaches the app's code through `@testable import MaqsDemo`, which the edit guard allows only there (S17); CI builds the demo and runs those tests. It is the only consumer in this repository and deliberately boring; it never names or imitates an app.
- The demo target builds in Swift 6 mode with default actor isolation `MainActor`, approachable concurrency, `ExistentialAny` and `MemberImportVisibility` (2026-12-03), as a new Xcode app does. Code that runs off the main actor says so: `nonisolated` on `SightLine` and on the `PlaceKind` names it reads, `@concurrent` on its `compute`, because under approachable concurrency a plain nonisolated async function runs on its caller's actor. `MaqsDemoTests` keeps the default isolation, nonisolated, so what it calls is `nonisolated` too, as `RequestedPacks`' parsing is.
- Never hand-edit `project.pbxproj`, entitlements or Info.plist capability keys: change build settings in Xcode's editor. After the root `Package.resolved` changes, run the skill `/resolve-demo-packages`.
- Before a package release, check by hand (steps in the README): the online map, downloading `friuli-venezia-giulia` (the `test` region is never published, ADR 0017), a relaunch during that download, the airplane-mode map, trail search, places along a bearing, the elevation profile, a growing track, and the VoiceOver and largest-text pass.

## Traps

- **Xcode has no `INFOPLIST_KEY_UIApplicationSupportsMultipleScenes`**, and a generated scene manifest always allows several scenes. The demo turns `INFOPLIST_KEY_UIApplicationSceneManifest_Generation` off and supplies the manifest in `Examples/MaqsDemo/MaqsDemo-Info.plist`, kept outside the synchronized folder so it is not also copied as a resource.
- **A `-key NO` launch argument reaches `UserDefaults` as the string `"NO"`**: `object(forKey:) as? Bool` is nil and `bool(forKey:)` is false. The demo's `-onlineTiles NO` relies on `bool(forKey:)`.
- **`PackID.isValidID` is internal to `MaqsCore`**, so the demo cannot call it: `RequestedPacks` checks the manifest's id rule (lowercase kebab-case of at most 64 characters) itself. `Maqs.install` refuses an invalid id anyway, as `notInCatalog`; the check only keeps a bad stored entry from showing that error at launch.
- **UIKit's background-session completion handler is not `@Sendable`**, but `Maqs.handleEventsForBackgroundURLSession` takes an `@Sendable` one, so a Swift 6 app forwards it through a `nonisolated(unsafe)` capture, as the demo's `AppDelegate` does.
- **A `GeometryReader` that ignores the safe area reports zero `safeAreaInsets`.** To give `MaqsMap.contentInsets` the bars, read them in a reader that keeps to the safe area and let only the map view ignore it.
