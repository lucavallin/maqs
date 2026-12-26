import Testing

@testable import MaqsUI

/// The look itself; what a map draws with it is `MapLineLookDrawingTests`.
@Suite struct MapLineLookTests {
    private typealias Value = WritableKeyPath<MapLineLook, Double> & Sendable

    /// Each value with its default and its range.
    private static let values: [(value: Value, standard: Double, range: ClosedRange<Double>)] = [
        (\.casingMargin, 4, 0...20), (\.edgeMargin, 5, 0...20), (\.edgeOpacity, 0.25, 0...1),
        (\.glowMargin, 8, 0...40), (\.glowOpacity, 0.6, 0...1), (\.glowBlur, 6, 0...20),
        (\.hiddenWidth, 3, 1...20), (\.hiddenOpacity, 0.5, 0...1),
    ]

    /// `value` for every value of the look, given when it is made.
    private func look(of value: Double) -> MapLineLook {
        MapLineLook(casingMargin: value, edgeMargin: value, edgeOpacity: value, glowMargin: value, glowOpacity: value,
                    glowBlur: value, hiddenWidth: value, hiddenOpacity: value)
    }

    @Test func theDefaultsAreTheMapsOwnLook() {
        let look = MapLineLook()
        #expect(Self.values.map { look[keyPath: $0.value] } == Self.values.map(\.standard))
        #expect(!look.liesUnderLabels)
        #expect(MapConfiguration().lineLook == look)
    }

    @Test func aValueInItsRangeIsKeptAsItIs() {
        for (value, _, range) in Self.values {
            for inside in [range.lowerBound, (range.lowerBound + range.upperBound) / 2, range.upperBound] {
                var changed = MapLineLook()
                changed[keyPath: value] = inside
                #expect(changed[keyPath: value] == inside)
                #expect(look(of: inside)[keyPath: value] == inside)
            }
        }
    }

    @Test func aValueOutsideItsRangeIsKeptWithinIt() {
        for (value, _, range) in Self.values {
            for (outside, kept) in [(range.lowerBound - 0.5, range.lowerBound), (range.upperBound + 0.5, range.upperBound)] {
                var changed = MapLineLook()
                changed[keyPath: value] = outside
                #expect(changed[keyPath: value] == kept)
                #expect(look(of: outside)[keyPath: value] == kept)
            }
        }
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func aValueThatIsNotFiniteCountsAsItsDefault(bad: Double) {
        #expect(look(of: bad) == MapLineLook())
        for (value, standard, _) in Self.values {
            var changed = look(of: 1)
            changed[keyPath: value] = bad
            #expect(changed[keyPath: value] == standard)
        }
    }
}
