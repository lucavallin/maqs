#if canImport(MapLibre)
import CoreLocation
import Foundation
import MaqsTestSupport
import SwiftUI
import Testing
import UIKit

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite {
    /// A map's marker images and line strokes for a legend, in the map's own accent. No view: they are drawn without
    /// one.
    @MainActor @Suite(.timeLimit(.minutes(1))) struct MapLegendTests {
        private let server = StubServer()
        private let directory: TemporaryDirectory
        /// An accent with a light and a dark variant: `#FF5500` and `#3366FF`.
        private static let accent = Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0x33 / 255.0, green: 0x66 / 255.0, blue: 1, alpha: 1)
                : UIColor(red: 1, green: 0x55 / 255.0, blue: 0, alpha: 1)
        })

        init() throws {
            directory = try TemporaryDirectory()
            GatewayState.shared.resetForTesting()
            NetworkTripwire.reset()
        }

        private func map() throws -> MaqsMap {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let seams = MapSeams(
                gatewaySession: server.configuration, connectivity: { AsyncStream { $0.yield(.online) } },
                gatewayReadInterval: .milliseconds(20))
            return try MaqsMap(maqs: maqs, configuration: MapConfiguration(accent: Self.accent), seams: seams)
        }

        @Test(arguments: [false, true])
        func aMarkersImageIsTheOneTheMapDrawsInItsAccent(dark: Bool) throws {
            let map = try map()
            let accent = Self.accent.resolved(dark: dark)
            for marker in [
                MapMarker(id: "a", coordinate: TestRegion.center),
                MapMarker(id: "b", coordinate: TestRegion.center, content: .count(3), isHidden: true),
            ] {
                for selected in [false, true] {
                    let legend = map.image(of: marker, selected: selected, dark: dark)
                    let drawn = MarkerImages.image(for: marker.content, hidden: marker.isHidden, selected: selected,
                                                   accent: accent, dark: dark)
                    #expect(legend.size == drawn.size)
                    #expect(legend.pngData() == drawn.pngData())
                }
            }
        }

        @Test(arguments: [false, true])
        func aLinesStrokesAreInTheMapsAccentForTheScheme(dark: Bool) throws {
            let strokes = try map().strokes(of: MapLine(id: "l", coordinates: []), active: true, dark: dark)
            let line = try #require(strokes.last)
            #expect(UIColor(line.color).sRGBValue == (dark ? 0x3366FF : 0xFF5500))
            #expect(strokes.map(\.width) == (dark ? [8, 5] : [9, 8, 5]))
        }
    }
}
#endif
