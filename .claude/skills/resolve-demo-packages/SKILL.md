---
description: Re-resolve the demo app's Package.resolved after the root Package.resolved changes (for example a MapLibre bump) and confirm both pin the same MapLibre revision. Use whenever Package.swift's dependencies or the root Package.resolved change.
---

# Re-resolve the demo's packages

The demo (`Examples/MaqsDemo/MaqsDemo.xcodeproj`) has its own `Package.resolved`, which Xcode writes and which must pin the same MapLibre revision as the root `Package.resolved`. Resolving keeps the pins a file already has, so the file is deleted first. Both files are generated: never edit either by hand.

1. Confirm the root `Package.resolved` changed only through `swift package resolve` or `swift package update`.
2. Delete the demo's file and resolve again:
   ```sh
   rm Examples/MaqsDemo/MaqsDemo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
   xcodebuild -resolvePackageDependencies -project Examples/MaqsDemo/MaqsDemo.xcodeproj
   ```
   If the `rm` is refused, ask the maintainer to run these two commands.
3. Compare the two pins; both lines must be equal:
   ```sh
   for f in Package.resolved Examples/MaqsDemo/MaqsDemo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved; do
     jq -r '.pins[] | select(.identity=="maplibre-gl-native-distribution") | "\(.state.version) \(.state.revision)"' "$f"
   done
   ```
4. Build the demo: `xcodebuild -project Examples/MaqsDemo/MaqsDemo.xcodeproj -scheme MaqsDemo -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build`, and grep the output for `": error:"`.
5. If the MapLibre version changed, run the other checks of `CONTRIBUTING.md`, *Updating MapLibre*: the release notes, each slice's privacy manifest, the signature and the simulator leg. Record the new values in a dated amendment to ADR 0017 in `docs/decisions.md`.
6. Commit both `Package.resolved` files and the ADR 0017 amendment, if there is one, with the `Package.swift` change; the commit body names the MapLibre version and that the demo was re-resolved.
