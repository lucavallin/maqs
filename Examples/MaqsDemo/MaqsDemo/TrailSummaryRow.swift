import MaqsData
import SwiftUI

/// A trail's number, name, ends and length.
struct TrailSummaryRow: View {
    let trail: TrailSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                if let ref = trail.ref { Text(ref).bold() }
                if let name = trail.name {
                    Text(name)
                } else if trail.ref == nil {
                    Text("Unnamed trail")
                }
            }
            if trail.from != nil || trail.to != nil {
                Text("\(trail.from ?? "?") to \(trail.to ?? "?")").font(.footnote).foregroundStyle(.secondary)
            }
            Text(details).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var details: String {
        var parts = [Measurement(value: trail.length / 1000, unit: UnitLength.kilometers).formatted(.length(digits: 1))]
        if let grade = trail.difficulty.grade { parts.append("difficulty \(grade) of 6") }
        if let ascent = trail.ascent {
            parts.append("\(Measurement(value: ascent, unit: UnitLength.meters).formatted(.length(digits: 0))) up")
        }
        parts.append(trail.region)
        return parts.joined(separator: " · ")
    }
}
