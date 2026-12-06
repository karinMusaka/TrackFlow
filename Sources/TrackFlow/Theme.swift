import AppKit
import SwiftUI
import TrackFlowCore

/// Chart & status colors (light / dark steps of the validated reference palette).
enum Theme {
    static let series = dynamic(light: 0x2A78D6, dark: 0x3987E5)
    static let seriesSoft = dynamic(light: 0xB7D3F6, dark: 0x1C5CAB)
    static let plan = dynamic(light: 0x8A8984, dark: 0x8F8E88)
    // Dark steps are lighter so small caption text keeps contrast on dark backgrounds.
    static let good = dynamic(light: 0x0CA30C, dark: 0x3DC93D)
    static let critical = dynamic(light: 0xD03B3B, dark: 0xF26B6B)
    static let warning = dynamic(light: 0xFAB219, dark: 0xFAC24A)

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
    }
}

extension PaceStatus {
    var color: Color {
        switch self {
        case .ahead: Theme.good
        case .onTrack: Theme.series
        case .behind: Theme.critical
        case .done: Theme.good
        case .noDeadline, .insufficientData: .secondary
        }
    }

    var symbol: String {
        switch self {
        case .ahead: "hare.fill"
        case .onTrack: "checkmark.circle.fill"
        case .behind: "exclamationmark.triangle.fill"
        case .done: "flag.checkered"
        case .noDeadline: "calendar.badge.exclamationmark"
        case .insufficientData: "ellipsis.circle"
        }
    }
}

struct PaceBadge: View {
    let status: PaceStatus
    var compact = false

    var body: some View {
        Label(status.label, systemImage: status.symbol)
            .font(compact ? .caption2.weight(.semibold) : .callout.weight(.semibold))
            .foregroundStyle(status.color)
            .padding(.horizontal, compact ? 6 : 10)
            .padding(.vertical, compact ? 2 : 4)
            .background(status.color.opacity(0.12), in: Capsule())
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

enum Fmt {
    static func date(_ d: Date?) -> String {
        guard let d else { return "—" }
        let f = DateFormatter()
        f.locale = L10n.current.locale
        f.dateFormat = L10n.current == .ja ? "M/d(E)" : "EEE, MMM d"
        return f.string(from: d)
    }

    static func relative(_ d: Date?) -> String {
        guard let d else { return "—" }
        if abs(d.timeIntervalSinceNow) < 60 { return L("たった今", "just now") }
        let f = RelativeDateTimeFormatter()
        f.locale = L10n.current.locale
        f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }

    static func num(_ x: Double?, _ p: Int = 1) -> String { x.map { String(format: "%.\(p)f", $0) } ?? "—" }
}
