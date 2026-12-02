#if canImport(UIKit)
internal import CryptoKit
import Foundation
import UIKit

/// The content digest of each picture an app hands the map as marker content, one per `UIImage` instance and
/// placement.
///
/// A digest hashes the picture as its marker shows it, drawn on a marker-sized square
/// (``MarkerImages/digestPixels(of:placement:)``), so the cost does not grow with the picture beyond the one decode
/// that drawing the marker needs anyway; hashing a camera photo's PNG data instead held the main actor for about a
/// second. The map names its markers again on every change of `markers` and of the selection, so each instance is
/// drawn once per placement and its digest kept for as long as the instance lives: the tables hold their pictures
/// weakly and compare them by identity. A picture with no size gets a token of its own instead, so two such pictures
/// never share a name.
@MainActor final class ImageDigests {
    /// The table every map uses. It is process-wide because ``MarkerImages/name(for:hidden:selected:accent:dark:)`` is
    /// a static function that every map calls, with no map to own a table, and a picture shown in several maps is then
    /// drawn and hashed once. It is bounded by the pictures still alive, which it holds weakly.
    static let shared = ImageDigests()

    private let filled = NSMapTable<UIImage, NSString>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private let fitted = NSMapTable<UIImage, NSString>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private let pixels: (UIImage, MarkerImages.Placement) -> Data?

    /// `pixels` turns a picture into the bytes its digest hashes; tests count its calls.
    init(pixels: @escaping (UIImage, MarkerImages.Placement) -> Data? = MarkerImages.digestPixels(of:placement:)) {
        self.pixels = pixels
    }

    /// The hex SHA-256 prefix of the picture as its marker places it, or `empty-<UUID>` for a picture with no size.
    func digest(of image: UIImage, placement: MarkerImages.Placement) -> String {
        let digests = placement == .fill ? filled : fitted
        if let known = digests.object(forKey: image) { return known as String }
        let digest = if let data = pixels(image, placement) {
            Self.hexPrefix(of: data)
        } else {
            "empty-" + UUID().uuidString
        }
        digests.setObject(digest as NSString, forKey: image)
        return digest
    }

    /// The first 8 bytes of the SHA-256 of `data` in hex: a name part that holds across launches, unlike `hashValue`.
    nonisolated static func hexPrefix(of data: Data) -> String {
        SHA256.hash(data: data).prefix(8).hexDigits
    }
}
#endif
