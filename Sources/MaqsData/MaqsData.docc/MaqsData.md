# ``MaqsData``

Query the trails, places, roads and administrative areas of the installed regions offline: search by name, what lies in
a cone or a box, the road a user is on, the bends ahead on it, the roads a recorded track covered, and the
municipality a position is in.

## Overview

``Trails``, ``Places``, ``Roads`` and ``Areas`` are actors, one per layer, that read the SQLite files of installed
region packs. Create each from the file URLs of its layer, which the app takes from `MaqsCore` (`InstalledFile.url`): this module
imports no other Maqs product. Several files of one layer are read together: a record found in more than one
comes back once, from the first file given, and with no files every query answers empty. `init(files:)` opens and
checks its files on the caller's thread, so on the main actor create a reader with no files and then `await`
``Trails/setFiles(_:)``, ``Places/setFiles(_:)``, ``Roads/setFiles(_:)`` or ``Areas/setFiles(_:)``.

Call `setFiles(_:)` on each reader after every install, update or removal. Apple's SQLite cannot read an open file
that was deleted or renamed over, so until then a query on a replaced file throws ``QueryError/unreadable(file:)``.

Files are opened read-only, as immutable SQLite URIs, and checked before use: the reader's layer, schema version 1,
the tables and columns it reads, and no view. Every failure is a ``QueryError``, which names a file by its last path
component, never its full path. Its messages are in English; an app that localizes switches on the cases it has
a text for. Any version, a minor one too, can add a case to one of the module's enums, such as ``QueryError`` or
``PlaceKind``, so give a `switch` over one a `default`. The module makes no network request, so a trail outside the
installed regions cannot be found. It builds for iOS and macOS alike and draws nothing.

``RoadMatcher`` finds the road a user is on from one position after another, over the files of a ``Roads``.
``Roads/match(_:)`` finds the roads of a whole recorded track, and ``Areas/coveredRoads(by:)`` how much of each area's
road such stretches cover.

``Roads/cornersAhead(from:distance:)`` gives the bends ahead of a user, how far off they are and how tight. A bend is
measured on the road's line as OpenStreetMap draws it: it says nothing about the surface, the width or the camber.

``Curvature`` measures a recorded track with the corner formula the pipeline applies to roads, so its score and corners
compare with those stored in the curvature files; it reads no file.

## Topics

### Readers

- ``Trails``
- ``Places``
- ``Roads``
- ``Areas``
- ``QueryArea``

### Trails

- ``Trail``
- ``TrailSummary``
- ``TrailID``
- ``TrailDifficulty``
- ``GeometryStatus``

### Places

- ``Place``
- ``PlaceID``
- ``PlaceKind``
- ``PlaceInCone``
- ``BearingCone``

### Roads, bends and corners

- ``RoadSegment``
- ``NearbySegment``
- ``RoadPosition``
- ``RoadBranch``
- ``OneWay``
- ``TravelDirection``
- ``Lookahead``
- ``PathStep``
- ``Fork``
- ``UpcomingBend``
- ``UpcomingCorner``
- ``Corner``
- ``Turn``

### Which road a user is on

- ``RoadMatcher``
- ``PositionFix``
- ``RoadMatch``

### What a track covered

- ``MatchedTrack``
- ``RoadStretch``
- ``CoveredRoads``

### Administrative areas

- ``Area``
- ``AreaOutline``

### Curvature of a recorded track

- ``Curvature``
- ``CurvatureAnalysis``

### Errors

- ``QueryError``
