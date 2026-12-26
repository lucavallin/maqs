#if canImport(MapLibre)
import SwiftUI
import UIKit

extension MaqsMap {
    /// The image this map draws for `marker` in the light or dark style, for an app that shows the marker outside the
    /// map, in a legend say. It comes from the code that draws the map's marker, in the configuration's accent, so the
    /// two cannot disagree. The label is not part of it. An artwork comes at the size the map draws it, at half its
    /// opacity when the marker is hidden; one of no size, which the map leaves out, comes back as it is.
    ///
    /// - Parameters:
    ///   - marker: The marker, as the app gives it to the map or would.
    ///   - selected: Whether to draw it as the selected marker, larger and with the accent's halo, or the artwork's
    ///     selected image.
    ///   - dark: Whether to draw it for the dark style.
    public func image(of marker: MapMarker, selected: Bool = false, dark: Bool) -> UIImage {
        MarkerImages.image(for: marker.content, hidden: marker.isHidden, selected: selected,
                           accent: accentColor(dark: dark), dark: dark)
    }

    /// The strokes this map draws for `line` in the light or dark style, bottom first, for an app that draws the line
    /// outside the map, in a legend say. They are the values the map's style is built from, with the configuration's
    /// accent and ``MapConfiguration/lineLook``, so a legend that draws each of them along a path draws
    /// the line as the map does.
    ///
    /// - Parameters:
    ///   - line: The line, as the app gives it to the map or would; its points do not matter.
    ///   - active: Whether to draw it as the active line (``activeLineID``), in the accent unless it has a colour of
    ///     its own.
    ///   - dark: Whether to draw it for the dark style.
    public func strokes(of line: MapLine, active: Bool, dark: Bool) -> [MapLine.Stroke] {
        LinePaint.strokes(of: line, active: active, dark: dark, accent: configuration.accent,
                          look: configuration.lineLook)
    }
}
#endif
