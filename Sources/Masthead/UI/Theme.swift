import SwiftUI

extension Color {
    /// A colour from a web hex number, e.g. `Color(hex: 0x042C53)`.
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

/// One colour family per section of the open notch, all readable on pure black.
enum SectionTint {
    case sessions
    case tasks
    case notes
    case clipboard
    case pullRequests
    case focus
    case calendar
    case media

    /// card, row, title, accent
    private var hexes: (UInt32, UInt32, UInt32, UInt32) {
        switch self {
        case .sessions: return (0x042C53, 0x0C447C, 0xB5D4F4, 0x85B7EB)
        case .tasks: return (0x173404, 0x27500A, 0xC0DD97, 0x97C459)
        case .notes: return (0x412402, 0x633806, 0xFAC775, 0xEF9F27)
        case .clipboard: return (0x4B1528, 0x72243E, 0xF4C0D1, 0xED93B1)
        case .pullRequests: return (0x04342C, 0x085041, 0x9FE1CB, 0x5DCAA5)
        case .focus: return (0x26215C, 0x3C3489, 0xCECBF6, 0xAFA9EC)
        case .calendar: return (0x501313, 0x791F1F, 0xF7C1C1, 0xF09595)
        case .media: return (0x4A1B0C, 0x712B13, 0xF5C4B3, 0xF0997B)
        }
    }

    /// The dark fill of a section's card on black.
    var card: Color { Color(hex: hexes.0) }
    /// The fill of a row inside the card, and of the selected tab.
    var row: Color { Color(hex: hexes.1) }
    /// Titles and the selected tab's name.
    var title: Color { Color(hex: hexes.2) }
    /// Icons and small marks.
    var accent: Color { Color(hex: hexes.3) }
}

extension NotchPage {
    /// The section colours of the page; Today mixes all of them, so it has none of its own.
    var tint: SectionTint? {
        switch self {
        case .today: return nil
        case .sessions: return .sessions
        case .tasks: return .tasks
        case .notes: return .notes
        case .clipboard: return .clipboard
        case .pullRequests: return .pullRequests
        case .calendar: return .calendar
        case .media: return .media
        }
    }

    /// The SF Symbol on the page's tab.
    var symbol: String {
        switch self {
        case .today: return "square.grid.2x2"
        case .sessions: return "terminal"
        case .tasks: return "checklist"
        case .notes: return "note.text"
        case .clipboard: return "doc.on.clipboard"
        case .pullRequests: return "arrow.triangle.pull"
        case .calendar: return "calendar"
        case .media: return "play.circle"
        }
    }
}
