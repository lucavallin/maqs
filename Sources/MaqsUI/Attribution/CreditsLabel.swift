#if canImport(UIKit)
import UIKit

/// Writes the credits on a still picture, which has no ``MapAttributionView``.
enum CreditsLabel {
    private static let margin: CGFloat = 4

    /// Draws `credits` into the current context, on a plate at the bottom left of a picture of `size`, wrapped to its
    /// width, in the colours of the map's labels.
    static func draw(_ credits: [MapCredit], in size: CGSize, dark: Bool) {
        guard !credits.isEmpty else { return }
        let palette = MapPalette.scheme(dark: dark)
        let text = NSAttributedString(
            string: credits.map(\.text).joined(separator: " · "),
            attributes: [.font: UIFont.systemFont(ofSize: 9), .foregroundColor: UIColor(hex: palette.text)])
        let room = CGSize(width: size.width - 2 * margin, height: .greatestFiniteMagnitude)
        let bounds = text.boundingRect(with: room, options: [.usesLineFragmentOrigin], context: nil)
        let plate = CGRect(x: 0, y: size.height - bounds.height.rounded(.up) - margin,
                           width: bounds.width.rounded(.up) + 2 * margin, height: bounds.height.rounded(.up) + margin)
        UIColor(hex: palette.casing).withAlphaComponent(0.8).setFill()
        UIRectFillUsingBlendMode(plate, .normal)
        text.draw(with: plate.insetBy(dx: margin, dy: margin / 2), options: [.usesLineFragmentOrigin], context: nil)
    }
}
#endif
