---
paths:
  - "Sources/MaqsPMTiles/**"
  - "Sources/MaqsTerrain/**"
  - "Tests/MaqsPMTilesTests/**"
  - "Tests/MaqsTerrainTests/**"
---

# MaqsPMTiles and MaqsTerrain

The shared PMTiles reader, which parses untrusted bytes, and the elevation module built on it.

## Rules

- The PMTiles reader (security-critical) parses untrusted bytes from local files: header, directories, varints and gzip via Compression, minimal and defensive. Every offset, length and varint is bounds-checked before a read; a corrupt, truncated or hostile file is a typed error, never a crash or an unbounded allocation. No feature beyond what `MaqsTerrain` and the tile gateway need; `package` access only [ENFORCED: guard-edit.py S19]. `MaqsTerrain` and `MaqsUI`'s tile gateway share it; MapLibre reads the overlay archives itself through `pmtiles://file://…`.
- Terrain: Terrarium DEM from VersaTiles only, the Mapterhorn build, 512 px WebP, z0–12; online `tiles.versatiles.org/tiles/elevation`, offline cut from `elevation-raster/elevation-raster.versatiles`. One encoding, one Swift decode path (ImageIO): elevation = (R × 256 + G + B / 256) − 32768. Attribution: Mapterhorn plus its DEM sources. `MaqsTerrain` imports `MaqsPMTiles` only, never `MaqsCore` or MapLibre [ENFORCED: guard-edit.py S03, S06]; it carries `TerrainVersion.string`.
- The terrain API is identical for local packs and online tiles, with bounded caches: decoded tiles by `memoryCacheBytes`, online tile bytes on disk by `diskCacheBytes`, 64 MiB each by default (ADR 0015); no unbounded in-memory tile cache. Profile sampling exposes earth-curvature and refraction corrections as parameters, not constants. The online path (`OnlineTerrainSource`) is a provider-compliance path: identifying User-Agent, never a no-cache header.

## Traps

- **Online and offline terrain are the same VersaTiles tiles** (terrarium, WebP, z0–12). The sampler has one decode path by design: terrarium WebP or PNG through ImageIO, for local archives and for `OnlineTerrainSource` (256 or 512 px) alike. Mapbox Terrain-RGB is a different encoding and not a drop-in; a second terrain source, even a terrarium one, is still an ADR. z12 is ~13 m per pixel at 46° N (512 px tiles); higher zooms exist only in Mapterhorn's regional archives and would exceed the asset limit for a whole region.
- **A sight line's in-sight test needs a margin** like `VisibilityOptions.margin`: with a 1.7 m eye on a slope, DEM noise a few metres away hides everything beyond it.
- **Compression's `COMPRESSION_ZLIB` is raw DEFLATE (RFC 1951), not gzip, and does not report where the stream ended.** PMTiles gzip sections are RFC 1952, so `Gzip.swift` parses the header by hand and finds the trailer by its CRC-32 and length (ADR 0015). Never hand a gzip member to Compression whole.
- **ImageIO's decoded pixel layout may vary** (bits per component, alpha position, byte order, row padding) between images, and perhaps between platforms: only macOS was probed (ADR 0015). `TerrariumDecoder` reads the provider bytes only for 8-bit RGB layouts it has checked and otherwise redraws in the image's own colour space; a redraw into another colour space would change the terrarium values. The fixture tiles are lossless WebP, so the values are exact.
- **URLSession disk-caches a response only when it is at most about 5 % of the disk capacity**, and only a 2xx. Keep `TerrainConfiguration.diskCacheBytes` well above 20 times the largest tile, or online tiles are never cached and every look downloads them again. A `URLCache` of 1 MiB wrote nothing to disk in a macOS probe, whatever the body size; tests that need files on disk use 64 MiB.
- **`URLSession.reset` empties the session's cookie and credential stores as well as its cache**, and a configuration from `.default` holds the app's shared ones, so the online session sets both to nil. When `reset` returns, the cache answers nothing and no file names a cleared URL, but the bodies sit in `fsCachedData_remove` until URLSession's own thread deletes them a moment later, and on the iOS Simulator that thread did not run while every thread of Swift's cooperative pool was busy (ADR 0015's amendment of 2026-12-09). `URLCache.removeAllCachedResponses()` is worse: it returns before anything is removed, and `cachedResponse(for:)` still answers right after it.
- **URLSession stores an answer a moment after `willCacheResponse` let it in, and a reset in between does not catch it** (macOS 27, 2026-12-26: nearly every time when the reset came at once, never once the request had ended). `CacheClears.begin()` waits for those requests first. The method is called for `bytes(for:delegate:)` too, on the task's delegate, and for a `URLProtocol`'s answer when its policy is `.allowed` (`StubResponse.isCacheable`).
- **`URLCache` writes in the background**: `storeCachedResponse` returns before the files exist, and a process that exits at once may never write them. A test that needs a response on disk polls the files for its bytes (`ClearTileCachesTests`).
