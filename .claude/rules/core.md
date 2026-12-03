---
paths:
  - "Sources/MaqsCore/**"
  - "Tests/MaqsCoreTests/**"
---

# MaqsCore: manifest, sources, downloads, storage

Discovery, downloads and installs. Two security-critical paths live here.

## Rules

- `MaqsCore` imports no MapLibre, no SQLite and no other Maqs module [ENFORCED: guard-edit.py S03, S06]. It carries `MaqsVersion.string` (the version trap is in `.claude/rules/swift.md`).
- Download and install (security-critical): bytes from the network land on the user's disk. SHA-256 verified against the manifest before an atomic install (CryptoKit; never hand-rolled cryptography); partial files never visible to readers; resumable without trusting the partial content; excluded from iCloud backup. A bad checksum is rejected and reported, never "installed anyway". Downloads are background `URLSession`, resumable, with install and download state observable from SwiftUI; the app declares the layers it needs and nothing else is fetched. Every external call can fail, time out or return garbage; a retried step is idempotent.
- Paths from untrusted input (security-critical): a file name, pack id or download key that comes from the manifest or other untrusted input becomes part of a path only as one checked component that stays inside its directory: not empty, no `/`, not `.` or `..`. Today `Manifest`'s file-name pattern, `PackID.isValidID` and `DownloadSession.Request.validKey` make that check. A new path built from such a value gets the same check, and a test that a hostile name (`..`, `../x`, `a/b`) is rejected. Never build a path or URL from untrusted text by concatenation.
- Manifest and `sources.json` parsing (security-critical): the manifest decides what gets downloaded and from where; `sources.json` decides which hosts the app talks to. Strict schema, HTTPS only, hosts limited to what the file declares, no URL assembled from user input. An old client must find data it understands (the compatibility rule in `docs/data-format.md`); an unknown version is a typed error. `sources.json` is fetched from `main`, cached, with the bundled copy as fallback; no provider URL lives in Swift logic.
- Clients make 0 GitHub API calls: only the `releases/latest/download/…` redirect and raw `main` fetches; never `api.github.com` [ENFORCED: guard-edit.py S10]. Every URLSession this package creates sets the identifying User-Agent; never `URLSession.shared` [ENFORCED: guard-edit.py S12].
- Installing or removing a pack while `MaqsData` has its file open breaks that reader's reads: see the libsqlite3 trap in `.claude/rules/sqlite.md`.

## Traps

- **`URLSessionConfiguration` is a class.** `DownloadSession` mutates the one it is given (it adds the User-Agent header), so `Maqs` hands each session its own copy; pass a fresh one in tests too.
- **`downloadTask(withResumeData:)` raises an Objective-C exception on malformed resume data**, which Swift cannot catch. `DownloadSession` deletes the blob and checks that it is a property-list dictionary before handing it over, so a bad blob crashes at most once.
- **The iOS Simulator does not read back a file protection class set on a file**, so the protection tests run on macOS only (`#if os(macOS)`). The macOS CI runner refuses a class on a directory (EINVAL, `macos-26-arm64`, 2026-10-28), so they also need `StorageTests.volumeKeepsProtectionClasses`: they run on a Mac and are skipped on CI. On macOS the default class is already Protected Until First User Authentication, which is the class `MaqsCore` sets on installed files so a locked-screen ride can read them (ADR 0016). A real device is unverified. While the Mac's screen is locked, macOS refuses writes into a Complete-class folder (NSCocoaErrorDomain 513, POSIX EPERM, seen 2026-12-02), and `volumeKeepsProtectionClasses` only checks that a class is kept, so `installedFileProtection` fails at its own setup, writing `p.sqlite` into `downloads`, instead of being skipped. If it is the only failure, run `ioreg -n Root -d1 -w0 | grep -o 'IOConsoleLocked[^,]*'` (`No` when unlocked), unlock and run it again; never edit the test.
- **A file keeps its own protection class when it is moved, and a new file takes its folder's** (macOS 27, 2026-12-03): an `.atomic` write makes a new file, so it lands in the folder's class unless the write passes one, and a Complete file `rename`d into a folder of another class stays Complete. That is why every write names its class and a finished download is marked after its move (ADR 0028). The tests make a folder refuse a class with the user-immutable flag (`.immutable`, EBADF) and a file unreadable with mode `000` (`FileHandle` then fails with NSCocoaErrorDomain 513 while its size still reads).
