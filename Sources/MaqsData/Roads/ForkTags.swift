/// A segment's tags as the lookahead's fork rule compares them: trimmed, runs of whitespace collapsed to one space,
/// lowercased, and nil when nothing is left.
struct ForkTags {
    let ref: String?
    let name: String?
    let highway: String?

    init(_ segment: RoadSegment) {
        ref = Self.normalised(segment.ref)
        name = Self.normalised(segment.name)
        highway = Self.normalised(segment.highway)
    }

    private static func normalised(_ text: String?) -> String? {
        guard let words = text?.split(whereSeparator: \.isWhitespace), !words.isEmpty else { return nil }
        return words.joined(separator: " ").lowercased()
    }
}
