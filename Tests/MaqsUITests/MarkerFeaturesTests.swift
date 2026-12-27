import CoreLocation
import Foundation
import Testing

@testable import MaqsUI

#if canImport(UIKit)
import UIKit
#endif

@Suite struct MarkerFeaturesTests {
    private func features(_ data: Data) throws -> [[String: Any]] {
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(object["features"] as? [[String: Any]])
    }

    private func properties(_ feature: [String: Any]) -> [String: Any] { feature["properties"] as? [String: Any] ?? [:] }

    private func key(
        _ id: String, lat: Double = 46.1, lon: Double = 12.2, label: String? = nil, hidden: Bool = false, rank: Double? = nil,
        spoken: String? = nil
    ) -> MarkerKey {
        MarkerKey(
            id: id, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), imageName: "img-\(id)", label: label,
            isHidden: hidden, rank: rank, accessibilityLabel: spoken
        )
    }

    /// The map view skips a marker update when the keys equal those it last set, so a field `==` missed would leave a
    /// changed marker undrawn.
    @Test func markerKeysDifferWhenAnyFieldTheDataCarriesDiffers() {
        let base = key("a", label: "Hut", rank: 3, spoken: "Hut, three")
        #expect(base == key("a", label: "Hut", rank: 3, spoken: "Hut, three"))
        let changes: [(field: String, change: (inout MarkerKey) -> Void)] = [
            ("id", { $0.id = "b" }),
            ("latitude", { $0.coordinate.latitude += 0.001 }),
            ("longitude", { $0.coordinate.longitude += 0.001 }),
            ("image", { $0.imageName = "img-b" }),
            ("label", { $0.label = nil }),
            ("hidden", { $0.isHidden = true }),
            ("rank", { $0.rank = 4 }),
            ("spoken label", { $0.accessibilityLabel = nil }),
            ("anchor", { $0.anchor = "bottom" }),
            ("lift", { $0.lift = 30 }),
            ("offset", { $0.offset = [0, 8] }),
            ("size", { $0.size = [40, 52] }),
            ("reading as text", { $0.readsAsText = true }),
        ]
        for (field, change) in changes {
            var other = base
            change(&other)
            #expect(base != other, "keys with a different \(field) compare equal")
        }
    }

    @Test func onlyAMarkerReadAsTextSaysSo() throws {
        var text = key("a")
        text.readsAsText = true
        let list = try features(MarkerFeatures.geoJSON([text, key("b")], selectedID: nil))
        #expect(properties(list[0])["maqs_a11y_text"] as? Bool == true)
        #expect(properties(list[1])["maqs_a11y_text"] == nil)
    }

    @Test func carriesTheSpokenLabelOnlyWhenTheAppGivesOne() throws {
        let list = try features(MarkerFeatures.geoJSON([key("a", spoken: "Peak, hidden"), key("b")], selectedID: nil))
        #expect(properties(list[0])["maqs_a11y"] as? String == "Peak, hidden")
        #expect(properties(list[1])["maqs_a11y"] == nil)
    }

    @Test func carriesTheRankOnlyWhenRanked() throws {
        let list = try features(MarkerFeatures.geoJSON([key("a", rank: 2565), key("b")], selectedID: nil))
        #expect(properties(list[0])["maqs_rank"] as? Double == 2565)
        #expect(properties(list[1])["maqs_rank"] == nil)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func aNonFiniteRankIsUnranked(_ rank: Double) throws {
        let list = try features(MarkerFeatures.geoJSON([key("bad", rank: rank), key("ok", rank: 3)], selectedID: nil))
        try #require(list.map { properties($0)["maqs_id"] as? String } == ["bad", "ok"])
        #expect(properties(list[0])["maqs_rank"] == nil)
        #expect(properties(list[1])["maqs_rank"] as? Double == 3)
    }

    @Test func anUnwritableCollectionIsWrittenEmpty() throws {
        let data = GeoJSONInput.featureCollection([["type": "Feature", "properties": ["n": Double.nan]]])
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["type"] as? String == "FeatureCollection")
        #expect((object["features"] as? [Any])?.isEmpty == true)
    }

    @Test func encodesPointsWithLongitudeFirstSelectionAndHiddenFlags() throws {
        let list = try features(MarkerFeatures.geoJSON([key("a", label: "Hut"), key("b", hidden: true)], selectedID: "a"))
        #expect(list.count == 2)
        let geometry = try #require(list[0]["geometry"] as? [String: Any])
        #expect(geometry["type"] as? String == "Point")
        #expect(geometry["coordinates"] as? [Double] == [12.2, 46.1])
        let first = properties(list[0])
        #expect(first["maqs_id"] as? String == "a")
        #expect(first["maqs_image"] as? String == "img-a")
        #expect(first["maqs_label"] as? String == "Hut")
        #expect(first["maqs_hidden"] as? Bool == false)
        #expect(first["maqs_selected"] as? Bool == true)
        let second = properties(list[1])
        #expect(second["maqs_hidden"] as? Bool == true)
        #expect(second["maqs_selected"] as? Bool == false)
    }

    @Test func omitsTheLabelKeyWithoutALabel() throws {
        let list = try features(MarkerFeatures.geoJSON([key("a")], selectedID: nil))
        #expect(properties(list[0])["maqs_label"] == nil)
    }

    @Test func duplicateIdsKeepTheLast() throws {
        let list = try features(MarkerFeatures.geoJSON([key("a", lat: 1, lon: 2), key("a", lat: 3, lon: 4)], selectedID: nil))
        #expect(list.count == 1)
        #expect((list[0]["geometry"] as? [String: Any])?["coordinates"] as? [Double] == [4, 3])
    }

    @Test func skipsMarkersWithBadCoordinates() throws {
        let list = try features(MarkerFeatures.geoJSON([
            key("nan", lat: .nan), key("lat", lat: -90.5), key("lon", lon: 200), key("ok"),
        ], selectedID: nil))
        #expect(list.map { properties($0)["maqs_id"] as? String } == ["ok"])
    }

    @Test func unknownSelectedIdMarksNothing() throws {
        let list = try features(MarkerFeatures.geoJSON([key("a")], selectedID: "zzz"))
        #expect(properties(list[0])["maqs_selected"] as? Bool == false)
    }

    /// The style draws the markers in the order of `maqs_order`, so the last of the array is on top.
    @Test func markersKeepTheAppsOrder() throws {
        let list = try features(MarkerFeatures.geoJSON([key("a"), key("b"), key("a"), key("c")], selectedID: nil))
        #expect(list.map { properties($0)["maqs_id"] as? String } == ["b", "a", "c"])
        #expect(list.map { properties($0)["maqs_order"] as? Int } == [0, 1, 2])
    }

    /// Of two markers with one id the last wins, also when it has nothing to draw.
    @Test func aMarkerWithoutAnImageIsLeftOut() throws {
        var empty = key("a")
        empty.imageName = ""
        let list = try features(MarkerFeatures.geoJSON([key("a"), key("b"), empty], selectedID: "a"))
        #expect(list.map { properties($0)["maqs_id"] as? String } == ["b"])
    }

    /// The markers the package draws stand on their centre, with nothing in the data to say so.
    @Test func aCentredMarkerCarriesNoPlacement() throws {
        let marker = try properties(#require(features(MarkerFeatures.geoJSON([key("a")], selectedID: nil)).first))
        for name in ["maqs_anchor", "maqs_lift", "maqs_offset", "maqs_size"] { #expect(marker[name] == nil, "\(name)") }
    }
}

#if canImport(UIKit)
/// What an app's own image puts in the data of its marker, made as the map makes it.
@MainActor @Suite struct ArtworkFeaturesTests {
    private func artwork(_ width: CGFloat, _ height: CGFloat, insets: UIEdgeInsets = .zero) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }.withAlignmentRectInsets(insets)
    }

    private func properties(
        _ artwork: MarkerArtwork, label: String? = nil, spoken: String? = nil, selected: Bool = false
    ) throws -> [String: Any]? {
        let marker = MapMarker(id: "a", coordinate: CLLocationCoordinate2D(latitude: 46.1, longitude: 12.2),
                               content: .artwork(artwork), label: label, accessibilityLabel: spoken)
        let name = MarkerImages.name(for: marker.content, hidden: false, selected: selected, accent: .orange, dark: false)
        let data = MarkerFeatures.geoJSON(
            [MarkerKey(marker, imageName: name, selected: selected, dark: false)], selectedID: selected ? "a" : nil)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(object["features"] as? [[String: Any]]).first?["properties"] as? [String: Any]
    }

    @Test func artworkOfNoSizeIsNotDrawn() throws {
        #expect(try properties(MarkerArtwork(image: UIImage())) == nil)
        #expect(try properties(MarkerArtwork(image: artwork(8, 8), selectedImage: UIImage()), selected: true) == nil)
        #expect(try properties(MarkerArtwork(image: artwork(8, 8), selectedImage: UIImage())) != nil)
    }

    @Test func aBottomAnchorReachesTheFeature() throws {
        let bottom = try #require(try properties(MarkerArtwork(image: artwork(40, 60), anchor: .bottom)))
        #expect(bottom["maqs_anchor"] as? String == "bottom")
        #expect(bottom["maqs_lift"] as? Double == 30)
        #expect(bottom["maqs_offset"] == nil && bottom["maqs_size"] == nil)
        let centred = try #require(try properties(MarkerArtwork(image: artwork(40, 60))))
        for name in ["maqs_anchor", "maqs_lift", "maqs_offset", "maqs_size"] { #expect(centred[name] == nil, "\(name)") }
    }

    /// The image of a selected marker can have another size, and stands by its own.
    @Test func aSelectedMarkerStandsByItsSelectedImage() throws {
        let content = MarkerArtwork(image: artwork(40, 60), selectedImage: artwork(60, 90), anchor: .bottom)
        #expect(try properties(content)?["maqs_lift"] as? Double == 30)
        #expect(try properties(content, selected: true)?["maqs_lift"] as? Double == 45)
    }

    /// 10 points of glow on the left, 20 above and 8 of shadow below: the middle or the bottom edge of what is left
    /// goes on the coordinate.
    @Test(arguments: [MarkerArtwork.Anchor.center, .bottom])
    func artworkStandsOnItsAlignmentRect(anchor: MarkerArtwork.Anchor) throws {
        let image = artwork(50, 88, insets: UIEdgeInsets(top: 20, left: 10, bottom: 8, right: 0))
        let marker = try #require(try properties(MarkerArtwork(image: image, anchor: anchor)))
        #expect(marker["maqs_size"] as? [Double] == [40, 60])
        #expect(marker["maqs_offset"] as? [Double] == (anchor == .bottom ? [-5, 8] : [-5, -6]))
        #expect(marker["maqs_lift"] as? Double == (anchor == .bottom ? 30 : nil))
    }

    /// Shrunk to a quarter, the shadow is a quarter as high.
    @Test func theAlignmentRectShrinksWithTheImage() throws {
        let image = artwork(512, 1024, insets: UIEdgeInsets(top: 0, left: 0, bottom: 64, right: 0))
        let marker = try #require(try properties(MarkerArtwork(image: image, anchor: .bottom)))
        #expect(marker["maqs_offset"] as? [Double] == [0, 16])
        #expect(marker["maqs_size"] as? [Double] == [128, 240])
        #expect(marker["maqs_lift"] as? Double == 120)
    }

    /// JSON cannot carry a number that is not finite, and one would cost the map every marker.
    @Test(arguments: [CGFloat.nan, .infinity, -.infinity])
    func insetsThatAreNotFiniteCountAsNone(_ inset: CGFloat) throws {
        let image = artwork(40, 60, insets: UIEdgeInsets(top: 0, left: 0, bottom: inset, right: 0))
        let marker = try #require(try properties(MarkerArtwork(image: image, anchor: .bottom)))
        #expect(marker["maqs_lift"] as? Double == 30)
        #expect(marker["maqs_offset"] == nil)
    }

    /// The map draws no text by an app's own image; VoiceOver still reads it.
    @Test func artworkCarriesNoDrawnLabel() throws {
        let content = MarkerArtwork(image: artwork(8, 8))
        let marker = try #require(try properties(content, label: "Hut"))
        #expect(marker["maqs_label"] == nil)
        #expect(marker["maqs_a11y"] as? String == "Hut")
        #expect(try properties(content, label: "Hut", spoken: "Hut, open")?["maqs_a11y"] as? String == "Hut, open")
        #expect(try #require(try properties(content))["maqs_a11y"] == nil)
    }
}
#endif
