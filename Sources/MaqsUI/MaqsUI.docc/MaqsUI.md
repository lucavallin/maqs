# ``MaqsUI``

Show the map in SwiftUI on iOS: the basemap, land cover, hillshade and the trails and places of installed regions,
with the app's filled areas, lines, growing tracks and markers, drawn the same way online and offline.

## Overview

Create a ``MaqsMap`` for the app's `Maqs` instance and show it with ``MaqsMapView``. Place ``MapAttributionView`` in
the app's chrome, because the data's licences require the credits on screen. The map is the model: the app sets its
``MapConfiguration``, areas, lines, tracks, markers and overlays, moves its camera, follows the user's location, and reads what it
reports, such as the camera, the connectivity, the credits and the last error. The map draws no controls of its own.
``MapSnapshotter`` draws the same map as a still picture, with no view.

The style is built at run time from the style the app chooses (``MapStyle``), the online sources in `sources.json` and
the PMTiles archives of the installed regions. Every tile request of the map goes through the module's tile gateway.
Inside an installed region it answers from the downloaded files and sends nothing, even with signal; elsewhere it
fetches the online provider's tiles with the User-Agent the app configured in `Maqs`, and after a 429 it pauses them
for at least a minute (``MaqsMap/onlineTilesPaused``). With no network the map shows what it cached from earlier
viewing; ``MaqsMap/clearTileCache()`` erases that cache, for an app that lets the user erase its data. Only the layers
the app's `MaqsConfiguration` names are drawn or requested. A tile request carries tile coordinates, never the user's
position.

The module is the only one in the package that links MapLibre Native, and no public declaration names a MapLibre
type. MapLibre's binary is iOS-only, so the map draws on iOS and iPadOS. On macOS the module still builds, with the
value types that describe the map's configuration and content, but ``MaqsMap``, ``MaqsMapView``,
``MapAttributionView``, ``MapMarker``, ``MarkerContent``, ``MarkerArtwork``, ``MapSnapshotter``, ``MapSnapshotRequest``
and ``MapSnapshot`` drop out. Error messages are in English; an app that
localizes switches on the cases it has a text for. Any version, a minor one too, can add a case to ``MapError``,
``MapHit`` or another of the module's enums, so give a `switch` over one a `default`.

## Topics

### Essentials

- ``MaqsMap``
- ``MaqsMapView``
- ``MapConfiguration``
- ``MapStyle``
- ``MapAttributionView``

### Content

- ``MapArea``
- ``MapLine``
- ``MapLineLook``
- ``MapTrack``
- ``MapMarker``
- ``MarkerContent``
- ``MarkerArtwork``
- ``MapOverlays``
- ``OverlayFeature``
- ``PointOfInterest``

### Legends

- ``MaqsMap/image(of:selected:dark:)``
- ``MaqsMap/strokes(of:active:dark:)``
- ``MapLine/Stroke``

### Still pictures

- ``MapSnapshotter``
- ``MapSnapshotRequest``
- ``MapSnapshot``

### Camera and location

- ``MapCamera``
- ``MapGestures``
- ``FollowMode``
- ``UserLocationMode``

### Taps

- ``MapTap``
- ``MapHit``

### Connectivity and credits

- ``Connectivity``
- ``MapCredit``

### Errors

- ``MapError``
