import Foundation
import MaqsCore

/// What the demo makes once, on first use. `Maqs` is made by the scene or by the app delegate when the system relaunches
/// the app for the download session's events; it allows one instance per background session identifier. The model,
/// with the map, its monitors and the location manager, is made only when the scene asks for it, never by the
/// delegate.
@MainActor
enum Demo {
    static let maqs = Result<Maqs, any Error> {
        var configuration = MaqsConfiguration(layers: [.basemap, .landcover, .terrain, .trails, .places, .boundaries],
                                               userAgent: userAgent)
        configuration.backgroundSessionIdentifier = "com.lucavallin.maqs.demo.downloads"
        // Launched with `-onlineTiles NO`, the package hands out no online source: no tile request leaves the device.
        // The argument arrives as the string "NO", which `bool(forKey:)` reads and a cast to Bool does not.
        let defaults = UserDefaults.standard
        configuration.onlineTiles = defaults.object(forKey: "onlineTiles") == nil || defaults.bool(forKey: "onlineTiles")
        return try Maqs(configuration: configuration)
    }

    static let model = Result<DemoModel, any Error> { try DemoModel(maqs: maqs.get()) }

    /// `MaqsDemo/<version> (iOS)`: the free tile provider asks every app to name itself.
    static var userAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return "MaqsDemo/\(version) (iOS)"
    }
}
