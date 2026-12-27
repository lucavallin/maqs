import CoreGraphics
import CoreLocation
import Testing

@testable import MaqsUI

/// What an app hears of where the moving marker is on the screen.
@Suite struct MovingMarkerPointTests {
    /// What the app hears in a view of 400 by 800 points while the marker is at `points` in turn; nil is no marker.
    private func told(_ points: [CGPoint?]) -> [CGPoint?] {
        var last = MovingMarkerPoint()
        return points.compactMap { point -> CGPoint?? in
            last.move(to: point, in: CGRect(x: 0, y: 0, width: 400, height: 800)) ? .some(last.value) : .none
        }
    }

    /// Every place the marker is drawn at, and each only once: a frame that something else asked for says nothing.
    @Test func aPointIsToldWhenItIsAnother() {
        let (one, other) = (CGPoint(x: 10, y: 20), CGPoint(x: 10, y: 20.5))
        #expect(told([one, one, other, other, one]) == [one, other, one])
    }

    /// Off the screen and gone are both no point, told once, also when it goes from the one to the other.
    @Test func offTheScreenAndGoneAreNoPoint() {
        let (inside, corner) = (CGPoint(x: 10, y: 20), CGPoint(x: 400, y: 800))
        #expect(told([inside, CGPoint(x: -1, y: 20), CGPoint(x: -5, y: 20), nil, corner, nil]) == [inside, nil, corner, nil])
    }

    /// An app that asked has no point yet, so there is nothing to tell while no marker shows.
    @Test func nothingIsToldBeforeThereIsAPoint() {
        #expect(told([nil, CGPoint(x: 500, y: 20), nil]).isEmpty)
    }

    /// A view that is new says where the marker is once more, also that it is gone, which the app may not know. An app that
    /// was told of no marker is not told so again.
    @Test func aNewViewTellsThePointAgain() {
        let here = CGPoint(x: 10, y: 20)
        var last = MovingMarkerPoint()
        /// What the app hears from a new view while the marker is at `points` in turn.
        func newView(_ points: [CGPoint?]) -> [CGPoint?] {
            last.repeatNext()
            return points.compactMap { point -> CGPoint?? in
                last.move(to: point, in: CGRect(x: 0, y: 0, width: 400, height: 800)) ? .some(last.value) : .none
            }
        }
        #expect(newView([nil]).isEmpty)
        #expect(newView([here, here]) == [here])
        #expect(newView([here, here]) == [here], "again, and once")
        #expect(newView([nil, nil]) == [nil])
        #expect(newView([nil]).isEmpty)
    }

    /// A tilted map can give a place behind the camera a point in the view. The place at that point is another.
    @Test func aPlaceIsItselfToAPointOnTheScreen() {
        func isSame(_ latitude: Double, _ longitude: Double, zoom: Double = 10) -> Bool {
            MovingMarkerPoint.isSame(CLLocationCoordinate2D(latitude: 46, longitude: 179.9999),
                                     CLLocationCoordinate2D(latitude: latitude, longitude: longitude), atZoom: zoom)
        }
        // A point at zoom 10 is 0.00069 degrees of longitude.
        #expect(isSame(46, 179.9999))
        #expect(isSame(46.0002, 179.9995))
        #expect(isSame(46, -180.0001), "the same place the other way round the world")
        #expect(!isSame(46.002, 179.9999))
        #expect(!isSame(46, 179.99))
        #expect(!isSame(46.0002, 179.9995, zoom: 14))
    }
}
