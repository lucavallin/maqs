import MaqsUI

/// The location button: hidden until the map shows the location, then the follow mode a tap steps through, from not
/// following to the position, the heading and back.
enum LocationButton {
    /// The map does not show the location.
    case hidden
    /// The map shows the location and does not follow it.
    case none
    /// The camera follows the position.
    case position
    /// The camera follows the position and turns with the heading, or with the course.
    case heading

    init(userLocation: UserLocationMode, followMode: FollowMode) {
        guard userLocation != .hidden else {
            self = .hidden
            return
        }
        self = switch followMode {
        case .none: .none
        case .position: .position
        case .heading, .course: .heading
        }
    }

    /// The follow mode a tap moves to; from `hidden`, the tap also shows the location.
    var next: FollowMode {
        switch self {
        case .hidden, .none: .position
        case .position: .heading
        case .heading: .none
        }
    }

    var systemImage: String {
        switch self {
        case .hidden, .none: "location"
        case .position: "location.fill"
        case .heading: "location.north.line.fill"
        }
    }

    /// What a tap does, as VoiceOver reads it.
    var label: String {
        switch self {
        case .hidden: "Show my location"
        case .none: "Follow my location"
        case .position: "Follow my location and heading"
        case .heading: "Stop following"
        }
    }
}
