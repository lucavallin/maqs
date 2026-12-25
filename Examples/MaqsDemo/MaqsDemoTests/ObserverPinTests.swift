import MaqsUI
import Testing
import UIKit
@testable import MaqsDemo

/// The observer's pin, which the demo draws itself.
@MainActor @Suite struct ObserverPinTests {
    @Test("the pin stands on its tip and has a variant for light and for dark maps, both of its size")
    func thePinHasTwoVariants() throws {
        let image = ObserverPin.artwork.image
        #expect(ObserverPin.artwork.anchor == .bottom)
        let variants = try [UIUserInterfaceStyle.light, .dark].map { style in
            let traits = UITraitCollection {
                $0.userInterfaceStyle = style
                $0.displayScale = image.scale
            }
            return try #require(image.imageAsset).image(with: traits)
        }
        #expect(variants.allSatisfy { $0.size == CGSize(width: 32, height: 42) })
        #expect(variants[0].pngData() != variants[1].pngData())
    }
}
