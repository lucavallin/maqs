#if canImport(UIKit)
import CoreLocation
import MaqsCore
import SwiftUI
import UIKit

/// What a still picture of the map shows, for ``MapSnapshotter/snapshot(_:)``: where it looks, its size, and the areas,
/// lines and markers on it.
///
/// The picture looks straight down with north at the top. The areas, lines and markers look as they do on a ``MaqsMap``
/// where none of them is active or selected, so a line without a colour of its own is grey: give the one that matters a
/// ``MapLine/color``. A ``MapTrack`` goes in as a line of its ``MapTrack/segments``. The trails and places of the
/// installed regions are not drawn.
public struct MapSnapshotRequest: Sendable {
    /// Where the picture looks.
    public enum Frame: Sendable {
        /// Centred on a coordinate at a zoom, which is kept within 0…22.
        case center(CLLocationCoordinate2D, zoom: Double)
        /// Around a box, as close as it fits inside the insets, for example room for the width of a line along its edge.
        /// The leading inset is the one on the left. It is fitted no closer than zoom 17, and a box of a single point gets
        /// zoom 15.
        case bounds(BoundingBox, insets: EdgeInsets)
    }

    /// Where the picture looks. Near the poles and at the lowest zooms the picture moves or zooms in until the world
    /// fills its height, as the map does.
    public var frame: Frame
    /// The size of the picture in points. In pixels, at ``scale``, a side is at most 4,096; ``MapSnapshotter`` says what
    /// a large picture costs.
    public var size: CGSize
    /// The pixels per point, 1 to 3: the display's scale for a picture shown at its size.
    public var scale: Double
    /// Whether the picture is drawn in the dark style.
    public var dark: Bool
    /// The areas on the picture, filled as ``MaqsMap/areas`` are, under the roads.
    public var areas: [MapArea]
    /// The lines on the picture, drawn as ``MaqsMap/lines`` are.
    public var lines: [MapLine]
    /// The markers on the picture, drawn as ``MaqsMap/markers`` are, above the lines.
    public var markers: [MapMarker]
    /// Whether the credits are written along the bottom of the picture, where they fit. The data's licences ask for them
    /// wherever the picture is shown: when ``MapSnapshot/drawsCredits`` is false, because this is or because the picture
    /// is too small, the app shows ``MapSnapshot/credits`` beside it.
    public var drawsCredits: Bool
    /// The longest the whole call may take, the wait behind other pictures included.
    public var timeout: Duration

    /// Creates a request.
    ///
    /// - Parameters:
    ///   - frame: Where the picture looks.
    ///   - size: The size of the picture in points.
    ///   - scale: The pixels per point, 1 to 3.
    ///   - dark: Whether the picture is drawn in the dark style.
    ///   - areas: The areas on the picture.
    ///   - lines: The lines on the picture.
    ///   - markers: The markers on the picture.
    ///   - drawsCredits: Whether the credits are written on the picture.
    ///   - timeout: The longest the whole call may take, the wait behind other pictures included.
    public init(
        frame: Frame, size: CGSize, scale: Double = 2, dark: Bool = false, areas: [MapArea] = [],
        lines: [MapLine] = [], markers: [MapMarker] = [], drawsCredits: Bool = true, timeout: Duration = .seconds(15)
    ) {
        self.frame = frame
        self.size = size
        self.scale = scale
        self.dark = dark
        self.areas = areas
        self.lines = lines
        self.markers = markers
        self.drawsCredits = drawsCredits
        self.timeout = timeout
    }
}

/// A still picture of the map, as ``MapSnapshotter/snapshot(_:)`` drew it.
public struct MapSnapshot: Sendable {
    /// The picture. It has no accessibility label: the app says what it shows.
    public let image: UIImage
    /// Whether every map tile the picture needed is on it.
    ///
    /// False when a tile was not on the device and the network could not give it: it failed or did not come in time,
    /// the device was offline, or online tiles are off or paused. False too where a map has a hole: an installed region
    /// without the layer, or whose file cannot be read, and a base pack that does not hold the tile. True where an
    /// installed region's file, or the provider, says that there is nothing on a tile, and where the picture used the
    /// copy an earlier one kept. A copy with nothing on it is used only until the provider's expiry has passed; after that
    /// such a tile counts as missing when the network cannot give it. The areas, lines and markers are on the picture
    /// either way, so an app can show an incomplete one and ask again later. Letters that the bundled fonts lack are left
    /// out and do not count.
    public let isComplete: Bool
    /// The credits of the sources the picture draws, whether or not they are written on it.
    public let credits: [MapCredit]
    /// Whether ``credits`` are written on ``image``. When this is false, for whatever reason, the app shows them beside
    /// the picture: the data's licences ask for them. It is false when the request turned them off, and when the picture
    /// is too small to write them whole in the lower third of its height.
    /// Today's credits fit on 150 by 120 points, or on 210 by 80.
    public let drawsCredits: Bool
    let camera: SnapshotCamera

    /// Where `coordinate` is on the picture, in points from its top left corner; outside the picture's bounds for a place
    /// it does not show. For drawing on top of ``image``.
    public func point(for coordinate: CLLocationCoordinate2D) -> CGPoint {
        camera.point(for: coordinate)
    }
}
#endif
