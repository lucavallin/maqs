/// Identifies a downloadable pack: a region from `regions.yaml`, or a base pack (ADR 0007).
///
/// Coded as its kind and its id, `{"kind":"region","id":"veneto"}` or `{"kind":"base","id":"triveneto"}`, the shape
/// `pack.json` stores (ADR 0029).
public enum PackID: Hashable, Sendable, Codable {
    /// A region, by its `regions.yaml` id (`"veneto"`).
    case region(String)
    /// A base pack, by its id (`"triveneto"`), one basemap file covering several regions at low zoom.
    case base(String)

    /// The directory name under `packs/`: `region-<id>` or `base-<id>`.
    var directoryName: String {
        switch self {
        case .region(let id): "region-\(id)"
        case .base(let id): "base-\(id)"
        }
    }

    /// The id as people read it in a message: `veneto` for a region, `base triveneto` for a base pack.
    var displayName: String {
        switch self {
        case .region(let id): id
        case .base(let id): "base \(id)"
        }
    }

    /// Whether the id follows the manifest's rule, so it can name a directory: lowercase kebab-case
    /// (`[a-z0-9]+(-[a-z0-9]+)*`), at most 64 characters. Every public entry point checks it before the id reaches a path.
    var isValid: Bool {
        switch self {
        case .region(let id), .base(let id): Self.isValidID(id)
        }
    }

    /// The one implementation of the id rule; the manifest validates its ids with it too.
    static func isValidID(_ id: String) -> Bool {
        id.unicodeScalars.count <= 64 && isKebabCase(id.unicodeScalars)
    }

    /// Lowercase kebab-case, `[a-z0-9]+(-[a-z0-9]+)*`, and not empty: the id rule without its length limit, which a
    /// file name's stem and a `sources.json` source id follow too. A plain loop rather than a Regex literal, which Swift
    /// compiles again at every call and the manifest would pay for at every entry.
    static func isKebabCase(_ scalars: some Sequence<Unicode.Scalar>) -> Bool {
        // Scalar by scalar, so a combining mark or a non-ASCII letter can never pass as part of a range.
        var afterHyphen = true   // at the start, too: an id cannot begin with a hyphen, and an empty one fails
        for scalar in scalars {
            switch scalar {
            case "a"..."z", "0"..."9":
                afterHyphen = false
            case "-":
                if afterHyphen { return false }
                afterHyphen = true
            default:
                return false
            }
        }
        return !afterHyphen
    }
}

extension PackID {
    private enum CodingKeys: String, CodingKey {
        case kind = "kind"
        case id = "id"
    }

    private enum Kind: String, Codable {
        case region
        case base
    }

    /// Decodes `{"kind":"region","id":"veneto"}` or `{"kind":"base","id":"triveneto"}`, and also the shape Swift
    /// synthesized before (`{"region":{"_0":"veneto"}}`), which version 0 of `pack.json` holds and an app may have
    /// saved; another kind is a `DecodingError`. The id is not checked here: every public entry point checks it
    /// before it reaches a path.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.kind) else {
            self = try Self.synthesizedShape(from: decoder)
            return
        }
        let id = try container.decode(String.self, forKey: .id)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .region: self = .region(id)
        case .base: self = .base(id)
        }
    }

    private enum SynthesizedKind: String, CodingKey {
        case region = "region"
        case base = "base"
    }

    private enum SynthesizedValue: String, CodingKey {
        case id = "_0"
    }

    /// The shape Swift synthesizes for the enum: exactly one of `region` and `base`, holding `{"_0": id}`.
    private static func synthesizedShape(from decoder: any Decoder) throws -> PackID {
        let container = try decoder.container(keyedBy: SynthesizedKind.self)
        guard container.allKeys.count == 1, let kind = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath,
                                                    debugDescription: "expected a kind and an id, or exactly one of region and base"))
        }
        let id = try container.nestedContainer(keyedBy: SynthesizedValue.self, forKey: kind)
            .decode(String.self, forKey: .id)
        switch kind {
        case .region: return .region(id)
        case .base: return .base(id)
        }
    }

    /// Encodes the kind and the id, `{"kind":"region","id":"veneto"}`.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .region(let id):
            try container.encode(Kind.region, forKey: .kind)
            try container.encode(id, forKey: .id)
        case .base(let id):
            try container.encode(Kind.base, forKey: .kind)
            try container.encode(id, forKey: .id)
        }
    }
}
