import CoreLocation
import MaqsCore
import MaqsUI
import SwiftUI
import Testing
@testable import MaqsDemo

/// What the demo asks for when it draws a picture to share.
@MainActor @Suite struct SharePictureTests {
    private let camera = MapCamera(
        center: CLLocationCoordinate2D(latitude: 46.1, longitude: 13.1), zoom: 12.5, heading: 40, pitch: 30,
        visibleBounds: BoundingBox(minLon: 13, minLat: 46, maxLon: 13.2, maxLat: 46.2))

    @Test("the picture has the map's centre, zoom, scheme and areas")
    func thePictureLooksWhereTheMapLooks() {
        let area = MapArea(id: "a", polygons: [], color: .red)
        let request = SharePicture.request(camera: camera, areas: [area], lines: [], tracks: [], markers: [], accent: .orange,
                                           dark: true)
        guard case .center(let center, let zoom) = request.frame else {
            Issue.record("not centred")
            return
        }
        #expect(center.latitude == 46.1 && center.longitude == 13.1 && zoom == 12.5)
        #expect(request.dark && request.drawsCredits)
        #expect(request.areas == [area])
    }

    @Test("a track goes in above the lines, with its gaps, in the accent unless it has a colour")
    func aTrackBecomesALine() {
        let point = CLLocationCoordinate2D(latitude: 46.1, longitude: 13.1)
        let plain = MapTrack(id: "a", segments: [[point, point], [point, point]], glows: true)
        let blue = MapTrack(id: "b", segments: [[point, point]], color: .blue, width: 8)
        let line = MapLine(id: "a", coordinates: [point, point])
        let request = SharePicture.request(camera: camera, areas: [], lines: [line], tracks: [plain, blue], markers: [],
                                           accent: .orange, dark: false)
        #expect(request.lines.count == 3)
        #expect(request.lines[0] == line)
        // A line and a track with one id are both drawn.
        #expect(Set(request.lines.map(\.id)).count == 3)
        #expect(request.lines[1].segments.count == 2 && request.lines[1].glows)
        #expect(request.lines[1].color == .orange && request.lines[1].width == 5)
        #expect(request.lines[2].color == .blue && request.lines[2].width == 8)
    }
}
