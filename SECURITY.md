# Security

## Reporting a vulnerability

Report it privately through GitHub: open the repository's Security tab and choose "Report a vulnerability". Please do not open a public issue for it. No package version is tagged yet, so reports apply to `main` and to the latest data release.

## Threat notes

**Downloads and installs (`MaqsCore`).** Region files come from GitHub Releases and land on the user's disk. Each file is checked for its size and its SHA-256 against the manifest before it moves into place; a file that fails is deleted and never installed, and readers never see a partial download. The manifest is decoded strictly: every entry URL must be HTTPS on the manifest's own host, and ids and file names are checked before they become paths. [ADR 0014](docs/decisions.md) has the rules. Fetching the manifest or `config/sources.json`, the package follows a redirect only to another HTTPS URL with a host and no user name or password: GitHub sends a release download on to its asset host, so the host may change, but the scheme may not.

**Parsing untrusted files.** PMTiles archives are read by the internal `MaqsPMTiles` reader, which checks every offset, length and varint before a read and caps the size of directories, tiles and metadata, so a truncated, corrupt or hostile archive never makes it read out of bounds or allocate without limit, and a malformed one is a typed error ([ADR 0015](docs/decisions.md)). The directory caps count inflated bytes, though, and a directory decodes to up to 8 times that, so the leaf directories a hostile archive makes the reader keep can reach about 2 GiB, which can be enough for iOS to end the app. `MaqsData` opens its SQLite files read-only and checks their metadata and tables before use ([ADR 0016](docs/decisions.md)). It rejects a file that defines a view, which could run any query, an endless one included, while the reader checks its tables, and it reads no value longer than 16 MiB, so one crafted row cannot make it allocate gigabytes. Matching a position to the roads counts what one step reads and follows, so a file with a million roads under one position or at one junction is a typed error too ([ADR 0041](docs/decisions.md)). The map's tile gateway reads an archive only for a URL that parses as a tile of its templates. `MaqsTerrain` reads an online tile's body only up to 4 MiB and the map's tile gateway up to 16 MiB, counting the bytes as they arrive, so an answer from the network, a gzip body URLSession inflates included, is dropped undecoded once it passes that size. `MaqsTerrain` decodes a tile only when its bytes carry a PNG or WebP signature and ImageIO detects the same type, so no other image decoder parses a tile from the network or an archive.

**Provider compliance.** Online tiles come from VersaTiles' free public server, which rate-limits by IP. Getting the apps that use this package blocked is the failure that matters, so the etiquette is code:

- Every request the package makes carries the app's identifying User-Agent, MapLibre's included. The map's tile gateway also sets it on each tile request it sends, whatever the request carried.
- No request carries a header that disables caching; the provider's `Cache-Control` decides.
- The map pauses online tiles after a 429, never a tight retry loop; [`docs/architecture.md`](docs/architecture.md#map) gives the lengths. On its own MapLibre would retry every tile when the 429's `Retry-After` runs out, within about a second against VersaTiles, or every 5 s without the header. `MaqsTerrain` pauses its own requests the same way.
- Inside an installed region the map sends no tile request, even with signal, and with `onlineTiles` off it sends none anywhere.
- The gateway, and `MaqsTerrain` for its online tiles, follow a redirect only to the same scheme, host and port, so tiles come only from the hosts `config/sources.json` names.

[`docs/architecture.md`](docs/architecture.md#map) describes the gateway, and [ADR 0017](docs/decisions.md) gives the reasons.

**Position.** A tile request carries tile coordinates, not the user's position, but the tiles requested around a user place them roughly ([`docs/architecture.md`](docs/architecture.md#terrain) has the estimate for terrain). An app with a strict privacy stance sets `onlineTiles` to false, and the package then sends no tile request at all. The package never logs a position in the clear.
