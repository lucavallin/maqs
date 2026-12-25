import MaqsUI
import UIKit

/// The observer's marker, an image the demo draws itself and the map takes as it is: a pin with its tip on the place, for
/// light and dark maps.
enum ObserverPin {
    /// Made once: the map looks at a picture once per `UIImage` instance.
    static let artwork = MarkerArtwork(image: image, anchor: .bottom)

    private static let image: UIImage = {
        let light = draw(body: UIColor(red: 0.78, green: 0.29, blue: 0.05, alpha: 1), edge: .white)
        let dark = draw(body: UIColor(red: 1, green: 0.62, blue: 0.3, alpha: 1), edge: UIColor(white: 0.1, alpha: 1))
        let asset = UIImageAsset()
        for (variant, style) in [(light, UIUserInterfaceStyle.light), (dark, .dark)] {
            // Without the scale UIKit would take the variant's pixels for points.
            asset.register(variant, with: UITraitCollection {
                $0.userInterfaceStyle = style
                $0.displayScale = variant.scale
            })
        }
        return asset.image(with: UITraitCollection {
            $0.userInterfaceStyle = .light
            $0.displayScale = light.scale
        })
    }()

    private static func draw(body: UIColor, edge: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 32, height: 42)).image { _ in
            let pin = UIBezierPath()
            pin.addArc(withCenter: CGPoint(x: 16, y: 16), radius: 15, startAngle: .pi * 5 / 6, endAngle: .pi / 6, clockwise: true)
            pin.addLine(to: CGPoint(x: 16, y: 41))
            pin.close()
            pin.lineWidth = 2
            pin.lineJoinStyle = .round
            body.setFill()
            edge.setStroke()
            pin.fill()
            pin.stroke()
            edge.setFill()
            UIBezierPath(ovalIn: CGRect(x: 11, y: 11, width: 10, height: 10)).fill()
        }
    }
}
