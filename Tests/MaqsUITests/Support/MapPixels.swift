#if canImport(MapLibre)
import MapLibre
import MetalKit
import Observation
import Testing
import UIKit

/// Reads back what a live map drew. In the hostless test bundle `drawHierarchy` and `layer.render` leave a Metal view
/// blank, so this stands between MapLibre's Metal view and its delegate, and keeps the texture of the last frame.
@MainActor @Observable final class MapPixels: NSObject, MTKViewDelegate {
    /// How many frames were drawn, for whoever waits for the next.
    private(set) var frames = 0
    private let view: MTKView
    private let renderer: any MTKViewDelegate
    @ObservationIgnored private var frame: (any MTLTexture)?

    init(_ mapView: MLNMapView) throws {
        func metalView(in view: UIView) -> MTKView? {
            view as? MTKView ?? view.subviews.lazy.compactMap(metalView(in:)).first
        }
        view = try #require(metalView(in: mapView), "MapLibre draws in no MTKView")
        renderer = try #require(view.delegate)
        super.init()
        // A texture that is only drawn to cannot be copied from.
        view.framebufferOnly = false
        view.delegate = self
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        renderer.mtkView(view, drawableSizeWillChange: size)
    }

    func draw(in view: MTKView) {
        // The view keeps one drawable for the length of a frame, so this is the one MapLibre draws to.
        frame = view.currentDrawable?.texture
        renderer.draw(in: view)
        frames += 1
    }

    /// The last frame, once the graphics processor has finished it.
    func read() throws -> Pixels {
        let frame = try #require(frame, "no frame has been drawn since")
        let (device, rowBytes) = (try #require(view.device), frame.width * 4)
        let buffer = try #require(device.makeBuffer(length: rowBytes * frame.height, options: .storageModeShared))
        let commands = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        let copy = try #require(commands.makeBlitCommandEncoder())
        copy.copy(from: frame, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: frame.width, height: frame.height, depth: 1), to: buffer,
                  destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * frame.height)
        copy.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        let bytes = Data(bytes: buffer.contents(), count: rowBytes * frame.height)
        // Metal's layers hold blue first.
        let layout = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let image = try #require(CGImage(
            width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: layout), provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        return try Pixels(UIImage(cgImage: image, scale: CGFloat(frame.width) / view.bounds.width, orientation: .up))
    }
}
#endif
