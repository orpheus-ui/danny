nonisolated enum SponsorBlockMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case skip
    case chapters

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: "Off"
        case .skip: "Skip"
        case .chapters: "Mark Chapters"
        }
    }
}
