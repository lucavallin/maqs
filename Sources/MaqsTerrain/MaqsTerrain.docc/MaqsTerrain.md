# ``MaqsTerrain``

Read the height of the ground from installed terrain archives and, where they have none, from an online source: at a
point, along a route or a profile, on a grid, and along the sight lines of a look or a panorama.

## Overview

``Terrain`` samples Terrarium elevation tiles, the same tiles offline and online, through one decode path. It tries the
installed archives first, the one with the highest zoom first, and the ``OnlineTerrainSource`` only for a tile no
archive has, so where an archive covers a point the call sends no request for it. The app passes the archive URLs of
its installed packs in ``TerrainConfiguration`` and again through ``Terrain/setArchives(_:)`` after an install or a
removal. The module never imports `MaqsCore`: the app builds the ``OnlineTerrainSource`` from `MaqsCore`'s
`TileSource` in a few lines.

Every sample is an ``ElevationSample``: an elevation in metres, or ``ElevationSample/missing(_:)`` with a
``MissingReason`` that tells "nothing here" from "try again later". A network failure is a value, so a route keeps its
local values while some online tiles fail. A damaged installed archive throws ``PMTilesError`` or
``TerrainError/undecodableTile``, and input outside the documented bounds throws ``TerrainError/invalidInput(_:)``.
``Terrain/visibility(of:from:options:)`` says whether each target is visible, hidden by known ground, or unknown where
ground is missing; it never guesses visible. ``Terrain/panorama(from:bearings:bands:options:)`` gives the highest ridge
in each distance band across a fan of bearings.

Online, the package keeps to a free server's etiquette. ``TerrainConfiguration/userAgent`` must identify the app; the
package appends its own token, and ``Terrain/init(configuration:)`` throws when an online source is set without one.
Responses go to an HTTP disk cache of ``TerrainConfiguration/diskCacheBytes`` that follows the server's
`Cache-Control`. At most four requests run at once, a 429 pauses every online request for 60 seconds, twice as long
after each further 429 up to 15 minutes, and one call fetches at most 128 tiles. Create one ``Terrain`` and share it:
each instance has its own pause and its own limits.

A tile request carries tile coordinates, not the position, but the tiles of one look form a ring around the observer
that places them within about 500 m, by a rough estimate. An app with a strict privacy stance builds no online source,
and the package then sends nothing. The package never logs a position in the clear.

Decoded tiles are cached up to ``TerrainConfiguration/memoryCacheBytes``, 64 MiB by default, and the cache is emptied
when the system reports memory pressure. ``Terrain/clearTileCaches()`` erases both caches, for an app that lets the user
erase its data: the online tiles on disk place the observer as their requests did. A call that is running at that moment
still answers and stores nothing more. The module builds for iOS and macOS
alike and draws nothing. Its error messages are in English; an app that localizes switches on the cases it
has a text for. Any version, a minor one too, can add a case to one of the module's enums, such as ``TerrainError`` or
``MissingReason``, so give a `switch` over one a `default`.

## Topics

### Essentials

- ``Terrain``
- ``TerrainConfiguration``
- ``OnlineTerrainSource``

### Samples and grids

- ``ElevationSample``
- ``MissingReason``
- ``TerrainArea``
- ``ElevationGrid``

### Profiles

- ``ProfileOptions``
- ``ElevationProfile``
- ``ProfilePoint``
- ``ZoomBands``
- ``ZoomBand``
- ``EarthModel``

### Line of sight

- ``Observer``
- ``ObserverHeight``
- ``SightTarget``
- ``VisibilityOptions``
- ``Visibility``

### Panorama

- ``PanoramaBearings``
- ``Panorama``
- ``PanoramaColumn``
- ``BandRidge``

### Errors

- ``TerrainError``
- ``PMTilesError``
