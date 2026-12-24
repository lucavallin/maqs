import CoreLocation
import MaqsCore
import MaqsUI
import Testing
@testable import MaqsDemo

/// Which colour each municipality gets, and what the map is told about them.
@Suite struct AreaFillTests {
    private func municipality(_ id: Int64, metres: Double, at longitude: Double = 8) -> AreaFill.Municipality {
        let ring = [(longitude, 46), (longitude + 1, 46), (longitude + 1, 47), (longitude, 46)].map {
            CLLocationCoordinate2D(latitude: $0.1, longitude: $0.0)
        }
        return AreaFill.Municipality(id: id, name: "Place \(id)", polygons: [[ring]], metres: metres)
    }

    @Test("a fifth of the municipalities has each colour, by the length of their roads")
    func theColoursFollowTheLengths() {
        let lengths: [Double] = [90, 10, 50, 0, 70, 30, 20, 80, 60, 40]
        let fill = AreaFill(lengths.enumerated().map { municipality(Int64($0.offset), metres: $0.element) })
        #expect(fill.areas.map(\.id) == ["3", "1", "6", "5", "9", "2", "8", "4", "7", "0"])
        #expect(fill.areas.map(\.color) == AreaFill.colors.flatMap { [$0, $0] })
    }

    @Test("fewer municipalities than colours get different ones")
    func aFewMunicipalities() {
        let fill = AreaFill([municipality(1, metres: 5), municipality(2, metres: 9)])
        #expect(fill.areas.map(\.color) == [AreaFill.colors[0], AreaFill.colors[2]])
    }

    @Test("the box holds all of them, and there is none without any")
    func theBoxHoldsAll() {
        let fill = AreaFill([municipality(1, metres: 5, at: 8), municipality(2, metres: 9, at: 5)])
        #expect(fill.bounds?.minLon == 5 && fill.bounds?.maxLon == 9 && fill.bounds?.minLat == 46 && fill.bounds?.maxLat == 47)
        #expect(AreaFill([]).bounds == nil && AreaFill([]).areas.isEmpty)
    }

    @Test("a tapped municipality is named with its kilometres of road")
    func aDescription() {
        #expect(AreaFill([municipality(7, metres: 12_400)]).descriptions["7"]?.hasPrefix("Place 7: 12") == true)
    }

    @Test("a second tap starts no second read, and the next one can start once the first has ended")
    func oneReadAtATime() throws {
        var reads = AreaFill.Reads()
        let started = reads.start()
        let first = try #require(started)
        #expect(reads.isReading)
        let second = reads.start()
        #expect(second == nil)
        let counts = reads.end(first)
        #expect(counts && !reads.isReading)
        let next = reads.start()
        #expect(next != nil)
    }

    @Test("a read begun before the files were opened again counts for nothing, also while a newer one runs")
    func aReadOfOldFilesIsDropped() throws {
        var reads = AreaFill.Reads()
        let started = reads.start()
        let old = try #require(started)
        reads.drop()
        #expect(!reads.isReading)
        let restarted = reads.start()
        let new = try #require(restarted, "the button works again at once")
        let oldCounts = reads.end(old)
        #expect(!oldCounts && reads.isReading)
        let newCounts = reads.end(new)
        #expect(newCounts)
    }
}
