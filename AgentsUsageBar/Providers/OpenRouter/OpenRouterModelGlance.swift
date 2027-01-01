import Foundation

/// The popover's short model list for one range of completed UTC days: the models that
/// cost the most, and one remainder for the rest.
struct OpenRouterModelGlance: Equatable, Sendable {
    static let maxRows = 5

    enum Range: CaseIterable, Hashable, Sendable {
        case yesterday, days7, days30

        var days: Int {
            switch self {
            case .yesterday: return 1
            case .days7: return 7
            case .days30: return 30
            }
        }

        var title: String {
            switch self {
            case .yesterday: return "Yesterday"
            case .days7: return "7 days"
            case .days30: return "30 days"
            }
        }

        var caption: String {
            self == .yesterday ? "yesterday" : "last \(title)"
        }
    }

    struct Row: Equatable, Identifiable, Sendable {
        /// The full model slug, such as `vendor/model`.
        let id: String
        let credits: Decimal
        /// Share of the range's credit spend, 0...1.
        let share: Double

        /// The slug up to and including its first slash; empty without one.
        var vendor: String {
            id.firstIndex(of: "/").map { String(id[...$0]) } ?? ""
        }

        var name: String { String(id.dropFirst(vendor.count)) }
    }

    let total: Decimal
    let rows: [Row]
    let moreCount: Int
    let moreCredits: Decimal
    /// The UTC day keys covered, oldest first.
    let dates: [String]

    init(_ breakdown: OpenRouterBreakdown) {
        let total = breakdown.totals.credits
        let shown = breakdown.models.prefix(Self.maxRows)
        self.total = total
        rows = shown.map { model in
            let credits = model.totals.credits
            let share = total > 0 ? NSDecimalNumber(decimal: credits / total).doubleValue : 0
            return Row(id: model.id, credits: credits, share: share)
        }
        moreCount = breakdown.models.count - shown.count
        moreCredits = breakdown.models.dropFirst(Self.maxRows).reduce(0) { $0 + $1.totals.credits }
        dates = breakdown.dates
    }

    /// Every range from one response, so switching range never waits.
    static func all(response: OpenRouterActivityResponse, utcToday: String) -> [Range: Self] {
        let utc = DayKeyOwner(timeZone: .gmt)
        return Dictionary(uniqueKeysWithValues: Range.allCases.map { range in
            let keys = (1...range.days).reversed().compactMap { utc.key(utcToday, addingDays: -$0) }
            return (range, Self(OpenRouterBreakdown(
                response: response, range: StatsRange(keys: keys, today: utcToday), utcToday: utcToday)))
        })
    }
}
