import CoreGraphics
import Testing

@testable import MaqsUI

#if canImport(UIKit)
import CoreLocation
#endif

@Suite struct MarkerAccessibilityTests {
    private func drawn(
        _ id: String, _ label: String?, _ x: CGFloat, _ y: CGFloat, spoken: String? = nil, selected: Bool = false
    ) -> DrawnMarker {
        DrawnMarker(id: id, label: label, spokenLabel: spoken, isSelected: selected, point: CGPoint(x: x, y: y))
    }

    @Test func oneButtonPerDrawnMarkerInReadingOrderLabelledWithItsLabelOrId() {
        let items = MarkerAccessibility.items([
            drawn("b", "Col Visentin", 200, 100),
            drawn("a", "Monte Pizzoc", 50, 100),
            drawn("a", "Monte Pizzoc", 50, 100),
            drawn("c", nil, 10, 300),
            drawn("off", "Away", -100, 0),
        ], in: CGRect(x: 0, y: 0, width: 400, height: 800), isActionable: true)
        #expect(items.map(\.id) == ["a", "b", "c"])
        #expect(items.map(\.label) == ["Monte Pizzoc", "Col Visentin", "c"])
        #expect(items[0].frame == CGRect(x: 28, y: 78, width: 44, height: 44))
    }

    /// An app can say what a marker means beyond its visible label, or keep a marker out of VoiceOver's reach with an
    /// empty spoken label; the selected marker says so.
    @Test func aSpokenLabelOverridesTheLabelAnEmptyOneHidesTheMarkerAndSelectionIsKept() {
        let items = MarkerAccessibility.items([
            drawn("glockner", "Großglockner", 50, 100, spoken: "Großglockner, hidden"),
            drawn("ring", nil, 100, 100, spoken: ""),
            drawn("pizzoc", "Monte Pizzoc", 150, 100, selected: true),
        ], in: CGRect(x: 0, y: 0, width: 400, height: 800), isActionable: true)
        #expect(items.map(\.label) == ["Großglockner, hidden", "Monte Pizzoc"])
        #expect(items.map(\.isSelected) == [false, true])
    }

    /// A marker that stands on its coordinate is drawn above it: VoiceOver's frame, and the tap it makes, go to its
    /// middle, also where the coordinate itself is out of view.
    @Test func voiceOverFramesABottomAnchoredMarkerWhereItIsDrawn() {
        var pin = drawn("pin", "Hut", 100, 300)
        pin.lift = 30
        var below = drawn("below", "Lake", 100, 810)
        below.lift = 60
        let items = MarkerAccessibility.items([pin, below], in: CGRect(x: 0, y: 0, width: 400, height: 800), isActionable: true)
        #expect(items.map(\.frame) == [CGRect(x: 78, y: 248, width: 44, height: 44), CGRect(x: 78, y: 728, width: 44, height: 44)])
    }

    /// A map whose app handles no tap shows its markers as labels: VoiceOver reads them as text and activating one
    /// does nothing, rather than offering a button that does nothing.
    @Test func withoutATapHandlerMarkersAreText() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        let markers = [drawn("a", "Monte Pizzoc", 50, 100), drawn("b", "Col Visentin", 200, 100, selected: true)]
        #expect(MarkerAccessibility.items(markers, in: bounds, isActionable: false).map(\.isActionable) == [false, false])
        #expect(MarkerAccessibility.items(markers, in: bounds, isActionable: true).map(\.isActionable) == [true, true])
        #expect(MarkerAccessibility.items(markers, in: bounds, isActionable: false).map(\.isSelected) == [false, true])
    }

    /// On a map that handles taps, a marker that cannot be tapped is read and offers nothing to do. A selected one still
    /// says so.
    @Test func aMarkerCanBeTextAmongButtons() {
        var text = drawn("start", "Start", 50, 100, selected: true)
        text.readsAsText = true
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        let items = MarkerAccessibility.items([text, drawn("hut", "Hut", 200, 100)], in: bounds, isActionable: true)
        #expect(items.map(\.label) == ["Start", "Hut"])
        #expect(items.map(\.isActionable) == [false, true])
        #expect(items.map(\.isSelected) == [true, false])
        #expect(MarkerAccessibility.items([text], in: bounds, isActionable: false).map(\.isActionable) == [false])
    }

    #if canImport(UIKit)
    /// A marker is a button unless it is made otherwise, by the initialiser there always was.
    @Test func aMarkerReadsAsTextOnlyWhenItSaysSo() {
        let here = CLLocationCoordinate2D(latitude: 46.1, longitude: 12.2)
        #expect(!MapMarker(id: "a", coordinate: here, label: "Hut").readsAsText)
        for readsAsText in [true, false] {
            let marker = MapMarker(id: "a", coordinate: here, label: "Hut", readsAsText: readsAsText)
            #expect(marker.readsAsText == readsAsText)
            #expect(MarkerKey(marker, imageName: "a", selected: false, dark: false).readsAsText == readsAsText)
        }
    }

    /// A marker with no label is read by the number or the plate it shows, a count as the locale writes it, rather than
    /// by its id, which may be a UUID. The app's spoken label and the label still come first; a marker that shows no
    /// text, or an empty plate, is read by its id.
    @Test func aMarkerWithNoLabelIsReadByTheNumberOrPlateItShowsBeforeItsId() {
        let here = CLLocationCoordinate2D(latitude: 46.1, longitude: 12.2)
        let markers = [
            MapMarker(id: "6F1C2A", coordinate: here, content: .plate("926")),
            MapMarker(id: "group", coordinate: here, content: .count(1234)),
            MapMarker(id: "hut", coordinate: here, content: .plate("926"), label: "Rifugio Bianchet"),
            MapMarker(id: "peaks", coordinate: here, content: .count(3), accessibilityLabel: "Three peaks"),
            MapMarker(id: "dot", coordinate: here),
            MapMarker(id: "blank", coordinate: here, content: .plate("")),
        ]
        let shown = markers.enumerated().map { index, marker in
            drawn(marker.id, marker.label, 10, 10 + 50 * CGFloat(index), spoken: MarkerAccessibility.spokenLabel(for: marker))
        }
        let items = MarkerAccessibility.items(shown, in: CGRect(x: 0, y: 0, width: 400, height: 800), isActionable: true)
        #expect(items.map(\.label) == ["926", 1234.formatted(), "Rifugio Bianchet", "Three peaks", "dot", "blank"])
    }
    #endif
}
