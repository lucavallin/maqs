#if canImport(UIKit)
import UIKit

/// Writes the credits on a still picture, which has no ``MapAttributionView``.
enum CreditsLabel {
    private static let margin: CGFloat = 4
    private static var attributes: [NSAttributedString.Key: Any] { [.font: UIFont.systemFont(ofSize: 9)] }

    /// Draws `credits` into the current context, on a plate at the bottom left of a picture of `size`, in the colours of
    /// the map's labels. False, and nothing drawn, when there are none or they have no ``plate(for:in:)``.
    static func draw(_ credits: [MapCredit], in size: CGSize, dark: Bool) -> Bool {
        let palette = MapPalette.scheme(dark: dark)
        let text = text(credits)
        guard let plate = plate(for: text, in: size) else { return false }
        text.addAttribute(.foregroundColor, value: UIColor(hex: palette.text), range: NSRange(location: 0, length: text.length))
        UIColor(hex: palette.casing).withAlphaComponent(0.8).setFill()
        UIRectFillUsingBlendMode(plate, .normal)
        text.draw(with: plate.insetBy(dx: margin, dy: margin / 2), options: [.usesLineFragmentOrigin], context: nil)
        return true
    }

    static func text(_ credits: [MapCredit]) -> NSMutableAttributedString {
        NSMutableAttributedString(string: credits.map(\.text).joined(separator: " · "), attributes: attributes)
    }

    /// Where `text` goes on a picture of `size`, wrapped to its width. Nil when it cannot be read whole there without
    /// hiding the map: when a word is wider than the picture, or the lines would take more than a third of its height.
    static func plate(for text: NSAttributedString, in size: CGSize) -> CGRect? {
        let width = size.width - 2 * margin
        let words = text.string.split(separator: " ").map { NSAttributedString(string: String($0), attributes: attributes) }
        guard let widest = words.map({ $0.size().width }).max(), widest <= width else { return nil }
        let room = CGSize(width: width, height: .greatestFiniteMagnitude)
        let bounds = text.boundingRect(with: room, options: [.usesLineFragmentOrigin], context: nil)
        let height = bounds.height.rounded(.up) + margin
        guard height <= size.height / 3 else { return nil }
        return CGRect(x: 0, y: size.height - height, width: bounds.width.rounded(.up) + 2 * margin, height: height)
    }
}
#endif
