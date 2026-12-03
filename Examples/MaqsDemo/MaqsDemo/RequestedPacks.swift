import Foundation
import MaqsCore

/// The packs the user asked for whose install has not ended, kept in `UserDefaults` so that after a relaunch the demo
/// calls `install(_:)` again for each: the package does not remember them and leaves that to the app (ADR 0033). Each
/// is stored as `region:<id>` or `base:<id>`, an array of strings under one key, rather than in `PackID`'s `Codable`
/// shape, which the package may change.
enum RequestedPacks {
    /// The `UserDefaults` key; a missing key is an empty list.
    static let key = "requestedPacks"

    /// The stored packs, in the order they were asked for. An entry that does not parse is dropped from the store too.
    static func load() -> [PackID] {
        let packs = read()
        write(packs)
        return packs
    }

    /// Stores `pack` after the others, unless it is stored already.
    static func add(_ pack: PackID) {
        let packs = read()
        if !packs.contains(pack) { write(packs + [pack]) }
    }

    /// Forgets `pack`.
    static func remove(_ pack: PackID) {
        write(read().filter { $0 != pack })
    }

    private static func read() -> [PackID] {
        // `stringArray(forKey:)` would answer nil for the whole array when one item is not a string; only that item is
        // dropped here.
        packs(from: (UserDefaults.standard.array(forKey: key) ?? []).compactMap { $0 as? String })
    }

    private static func write(_ packs: [PackID]) {
        if packs.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(entries(for: packs), forKey: key)
        }
    }

    // MARK: Entries

    /// The packs `entries` names, in order, each once. An entry that is not `region:<id>` or `base:<id>` with a valid
    /// id is left out.
    nonisolated static func packs(from entries: [String]) -> [PackID] {
        var packs: [PackID] = []
        for entry in entries {
            guard let pack = pack(from: entry), !packs.contains(pack) else { continue }
            packs.append(pack)
        }
        return packs
    }

    /// `region:<id>` or `base:<id>` for each pack, in order.
    nonisolated static func entries(for packs: [PackID]) -> [String] {
        packs.map { pack in
            switch pack {
            case .region(let id): "region:\(id)"
            case .base(let id): "base:\(id)"
            }
        }
    }

    private nonisolated static func pack(from entry: String) -> PackID? {
        guard let colon = entry.firstIndex(of: ":") else { return nil }
        let id = String(entry[entry.index(after: colon)...])
        guard isValidID(id) else { return nil }
        switch entry[..<colon] {
        case "region": return .region(id)
        case "base": return .base(id)
        default: return nil
        }
    }

    /// The manifest's id rule, lowercase kebab-case (`[a-z0-9]+(-[a-z0-9]+)*`) of at most 64 characters
    /// (`docs/data-format.md`). `Maqs` checks the same rule but does not export it; it refuses an invalid id too, so
    /// this only keeps such an entry from reaching `install(_:)` and showing an error at launch.
    private nonisolated static func isValidID(_ id: String) -> Bool {
        id.unicodeScalars.count <= 64 && id.split(separator: "-", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
        }
    }

    // MARK: Installs

    /// The installs started of each pack, numbered. When an install ends, only the newest of its pack drops the pack
    /// from the store: after a cancel and a second tap, the cancelled install can end while the new one still runs, and
    /// a relaunch at that moment must still find the pack.
    nonisolated struct Installs {
        private var newest: [PackID: Int] = [:]

        /// Numbers a new install of `pack`; pass the number to ``isNewest(_:of:)`` when the install ends.
        mutating func start(_ pack: PackID) -> Int {
            let number = (newest[pack] ?? 0) + 1
            newest[pack] = number
            return number
        }

        /// Whether install `number` of `pack` is the newest one started.
        func isNewest(_ number: Int, of pack: PackID) -> Bool {
            newest[pack] == number
        }
    }
}
