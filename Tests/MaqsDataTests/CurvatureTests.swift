import CoreLocation
import Testing
@testable import MaqsData

@Suite struct CurvatureTests {
    private func line(_ pairs: [[Double]]) -> [CLLocationCoordinate2D] {
        pairs.map { CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) }
    }

    private func expectMatches(
        _ analysis: CurvatureAnalysis, _ golden: DataGolden.Analysis, _ label: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(analysis.merged.count == golden.merged.count, "\(label): merged count", sourceLocation: sourceLocation)
        for (mine, theirs) in zip(analysis.merged, golden.merged) {
            #expect(abs(mine.longitude - theirs[0]) <= 1e-12 && abs(mine.latitude - theirs[1]) <= 1e-12, "\(label): merged",
                    sourceLocation: sourceLocation)
        }
        #expect(abs(analysis.length - golden.lengthM) <= 1e-6, "\(label): length", sourceLocation: sourceLocation)
        #expect(abs(analysis.score - golden.score) <= 1e-6, "\(label): score", sourceLocation: sourceLocation)
        #expect(analysis.corners.count == golden.corners.count, "\(label): corner count", sourceLocation: sourceLocation)
        for (mine, theirs) in zip(analysis.corners, golden.corners) {
            #expect(mine.ordinal == theirs.ordinal, "\(label): ordinal", sourceLocation: sourceLocation)
            #expect(mine.turn.rawValue == theirs.direction, "\(label): turn", sourceLocation: sourceLocation)
            #expect(abs(mine.minRadius - theirs.minRadiusM) <= 1e-6, "\(label): minRadius", sourceLocation: sourceLocation)
            #expect(abs(mine.entry - theirs.entryM) <= 1e-6, "\(label): entry", sourceLocation: sourceLocation)
            #expect(abs(mine.apexDistance - theirs.apexM) <= 1e-6, "\(label): apexDistance", sourceLocation: sourceLocation)
            #expect(abs(mine.exit - theirs.exitM) <= 1e-6, "\(label): exit", sourceLocation: sourceLocation)
            #expect(
                abs(mine.apex.longitude - theirs.apex[0]) <= 1e-12 && abs(mine.apex.latitude - theirs.apex[1]) <= 1e-12,
                "\(label): apex", sourceLocation: sourceLocation)
        }
    }

    @Test func everyFixtureSegmentRescoresLikeThePipeline() throws {
        let golden = try DataGolden.load()
        #expect(!golden.segments.isEmpty)
        for segment in golden.segments {
            let analysis = try Curvature.analyze(line(segment.coordinates))
            expectMatches(analysis, segment.analysis, "way \(segment.osmWayId)")
        }
    }

    @Test func everySyntheticTrackScoresLikeThePipeline() throws {
        let golden = try DataGolden.load()
        #expect(!golden.tracks.isEmpty)
        for track in golden.tracks {
            let analysis = try Curvature.analyze(line(track.input))
            expectMatches(analysis, track.analysis, track.name)
        }
    }

    @Test(arguments: [0, 1, 2])
    func anEmptyOnePointOrTwoPointInputScoresZeroWithNoCorners(points: Int) throws {
        let input = Array([
            CLLocationCoordinate2D(latitude: 46.1, longitude: 12.25), CLLocationCoordinate2D(latitude: 46.1001, longitude: 12.2501),
        ].prefix(points))
        let analysis = try Curvature.analyze(input)
        #expect(analysis.score == 0)
        #expect(analysis.corners.isEmpty)
        #expect(analysis.merged.count == points)
    }

    /// Latitude and longitude: the no-fix value, NaN, infinity and two values out of range.
    @Test(arguments: [(-180.0, -180.0), (.nan, 12), (46, .infinity), (91, 12), (46, 181)])
    func aNaNOrOutOfRangeCoordinateIsInvalidInput(latitude: Double, longitude: Double) {
        let good = CLLocationCoordinate2D(latitude: 46.1, longitude: 12.25)
        let point = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        let expected = QueryError.invalidInput("a coordinate is not finite or is out of range")
        #expect(throws: expected) { try Curvature.analyze([good, point, good]) }
        #expect(throws: expected) { try Curvature.analyze([point]) }
    }
}
