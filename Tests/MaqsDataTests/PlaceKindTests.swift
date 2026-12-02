import Testing

@testable import MaqsData

@Suite struct PlaceKindTests {
    @Test func readsTownsAndCities() {
        #expect(PlaceKind(column: "town") == .town)
        #expect(PlaceKind(column: "city") == .city)
        #expect(PlaceKind.town.column == "town")
        #expect(PlaceKind.city.column == "city")
    }

    @Test(arguments: [
        PlaceKind.pass, .peak, .volcano, .saddle, .alpineHut, .wildernessHut, .shelter, .city, .town, .village, .hamlet,
        .isolatedDwelling,
    ])
    func everyKnownKindRoundTrips(kind: PlaceKind) {
        #expect(PlaceKind(column: kind.column) == kind)
    }

    @Test func anUnknownKindStaysOther() {
        #expect(PlaceKind(column: "suburb") == .other("suburb"))
    }
}
