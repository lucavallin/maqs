import MaqsData

// Nonisolated: the sight line, which runs off the main actor, names a place by its kind.
nonisolated extension PlaceKind {
    /// The kind in words.
    var displayName: String {
        switch self {
        case .pass: "Pass"
        case .peak: "Peak"
        case .volcano: "Volcano"
        case .saddle: "Saddle"
        case .alpineHut: "Alpine hut"
        case .wildernessHut: "Wilderness hut"
        case .shelter: "Shelter"
        case .city: "City"
        case .town: "Town"
        case .village: "Village"
        case .hamlet: "Hamlet"
        case .isolatedDwelling: "Isolated dwelling"
        case .other(let kind): kind
        }
    }
}
