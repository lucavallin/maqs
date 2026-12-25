# ``MaqsCore``

Discover the region packs of the latest data release, download and verify them, and keep them installed on the device.

## Overview

`MaqsCore` reads the `manifest.json` of the latest data release and lists its region and base packs in a ``Catalog``,
filtered to the layers the app declares in ``MaqsConfiguration``. ``Maqs/install(_:network:)`` downloads a pack's files,
over any network or only over those that are not metered (``DownloadNetwork``), and checks each file's size and SHA-256
against the manifest before anything is installed; an app sees the previous pack or the new one, never a mix. Installed
files stay out of iCloud backup. ``Maqs/installedPack(_:)`` returns them, for `MaqsData` and `MaqsTerrain` to open.
``Maqs/onlineSources`` lists the online tile providers from `sources.json`, for use outside the installed regions.

Create one ``Maqs`` per process and read its ``MaqsState`` from SwiftUI: the catalog, each pack's ``PackState`` and the
last refresh error. The module builds for iOS and macOS alike and draws nothing. On iOS, set
``MaqsConfiguration/backgroundSessionIdentifier`` so downloads go on while the app is suspended.

The module uses system frameworks only and never calls the GitHub API: the manifest comes through the release's
`releases/latest/download/` address. Its error messages are in English; an app that localizes switches on the cases it
has a text for. Any version, a minor one too, can add a case to one of the module's enums, such as ``Layer`` or
``DownloadError``, so give a `switch` over one a `default`.

## Topics

### Essentials

- ``Maqs``
- ``MaqsConfiguration``
- ``MaqsState``

### Catalog

- ``Catalog``
- ``PackSummary``
- ``PackID``
- ``Layer``
- ``LayerAvailability``
- ``PackStatus``
- ``Attribution``
- ``BoundingBox``
- ``RefreshPolicy``

### Installs and their states

- ``PackState``
- ``DownloadProgress``
- ``DownloadNetwork``
- ``InstalledPack``
- ``InstalledFile``
- ``DiskUsage``

### Online sources

- ``OnlineSources``
- ``TileSource``

### Errors

- ``MaqsError``
- ``ManifestError``
- ``DownloadError``
- ``StorageError``
- ``SourcesError``
