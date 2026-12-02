import Foundation

extension Duration {
    /// The duration as a `TimeInterval`, to compare with the age of a cached document.
    var seconds: TimeInterval {
        let (s, attos) = components
        return TimeInterval(s) + TimeInterval(attos) / 1e18
    }
}
