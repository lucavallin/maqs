import Foundation

extension FormatStyle where Self == Measurement<UnitLength>.FormatStyle {
    /// A length in the unit it is given in, abbreviated, with `digits` decimals: "12.3 km", "1,234 m".
    nonisolated static func length(digits: Int) -> Self {
        .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(digits)))
    }
}
