import Foundation
import Testing
import MaqsTestSupport

// Edits of the fixture manifest's JSON object, for tests that need it altered or broken. They walk the JSON with
// `#require`, so a fixture whose shape changed fails the calling test instead of trapping the whole run. They live here
// rather than in MaqsTestSupport, which does not import Testing.

/// Applies `change` to the first pack of `list` (`"regions"` or `"base"`) in a manifest object.
func editFirstPack(of manifest: inout [String: Any], in list: String = "regions",
                   sourceLocation: SourceLocation = #_sourceLocation,
                   _ change: (inout [String: Any]) throws -> Void) throws {
    var packs = try #require(manifest[list] as? [[String: Any]], sourceLocation: sourceLocation)
    var pack = try #require(packs.first, sourceLocation: sourceLocation)
    try change(&pack)
    packs[0] = pack
    manifest[list] = packs
}

/// Applies `change` to the layers of the first pack of `list` in a manifest object.
func editLayers(of manifest: inout [String: Any], in list: String = "regions",
                sourceLocation: SourceLocation = #_sourceLocation,
                _ change: (inout [String: [[String: Any]]]) throws -> Void) throws {
    try editFirstPack(of: &manifest, in: list, sourceLocation: sourceLocation) { pack in
        var layers = try #require(pack["layers"] as? [String: [[String: Any]]], sourceLocation: sourceLocation)
        try change(&layers)
        pack["layers"] = layers
    }
}

/// Applies `change` to entry `index` of `layer` in the first pack of `list` in a manifest object.
func editEntry(of manifest: inout [String: Any], _ layer: String, _ index: Int = 0, in list: String = "regions",
               sourceLocation: SourceLocation = #_sourceLocation,
               _ change: (inout [String: Any]) throws -> Void) throws {
    try editLayers(of: &manifest, in: list, sourceLocation: sourceLocation) { layers in
        var entries = try #require(layers[layer], sourceLocation: sourceLocation)
        try #require(entries.indices.contains(index), sourceLocation: sourceLocation)
        try change(&entries[index])
        layers[layer] = entries
    }
}

/// The fixture manifest as a release from before the boundaries layer lists it.
func manifestWithoutBoundaries(sourceLocation: SourceLocation = #_sourceLocation) throws -> Data {
    try Fixtures.manifestJSON { object in
        try editLayers(of: &object, sourceLocation: sourceLocation) { layers in
            let removed = layers.removeValue(forKey: "boundaries")
            try #require(removed != nil, sourceLocation: sourceLocation)
        }
    }
}

/// The fixture manifest with entry `index` of `layer` in the first pack of `list` changed by `change`.
func mutatingEntry(_ layer: String, _ index: Int = 0, in list: String = "regions",
                   sourceLocation: SourceLocation = #_sourceLocation,
                   _ change: (inout [String: Any]) throws -> Void) throws -> Data {
    try Fixtures.manifestJSON { object in
        try editEntry(of: &object, layer, index, in: list, sourceLocation: sourceLocation, change)
    }
}
