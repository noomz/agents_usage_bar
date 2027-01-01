import SwiftUI

/// The OpenRouter row's expandable model list. The activity endpoint has completed UTC days
/// only, so the list never covers today; the row above it shows today's spend.
struct OpenRouterGlanceSection: View {
    @Environment(\.openRouterActivity) private var loader
    let now: Date

    @State private var phase = OpenRouterGlanceList.Phase.loading
    @State private var attempt = 0
    @State private var isExpanded = false
    @State private var range = OpenRouterModelGlance.Range.days7

    private struct LoadKey: Hashable {
        let day: String
        let slot: Int
        let attempt: Int
    }

    var body: some View {
        OpenRouterGlanceList(
            phase: loader == nil ? .missingKey : phase,
            isExpanded: $isExpanded,
            range: $range,
            retry: { phase = .loading; attempt += 1 }
        )
        .task(id: loadKey) { await load() }
    }

    private static let checkInterval: TimeInterval = 5 * 60

    /// Changes at UTC midnight and every few minutes, so an open popover picks up a day
    /// published late. The loader decides when to fetch and otherwise answers from memory.
    private var loadKey: LoadKey {
        LoadKey(
            day: DayKeyOwner(timeZone: .gmt).key(for: now),
            slot: Int(now.timeIntervalSince1970 / Self.checkInterval),
            attempt: attempt)
    }

    private func load() async {
        guard let loader else { return }
        do {
            let glances = try await loader.glances()
            if !Task.isCancelled { phase = .loaded(glances) }
        } catch {
            guard !Task.isCancelled else { return }
            let denied = (error as? HTTPError).map { [401, 403].contains($0.status) } ?? false
            phase = denied ? .denied : .failed
        }
    }
}

struct OpenRouterGlanceList: View {
    enum Phase: Equatable {
        case loading
        case missingKey
        case denied
        case failed
        case loaded([OpenRouterModelGlance.Range: OpenRouterModelGlance])
    }

    let phase: Phase
    @Binding var isExpanded: Bool
    @Binding var range: OpenRouterModelGlance.Range
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if isExpanded { content }
        }
        .font(.caption2)
        .monospacedDigit()
        .padding(.top, 2)
        .padding(.bottom, isExpanded ? 4 : 0)
    }

    private var glance: OpenRouterModelGlance? {
        if case .loaded(let glances) = phase { return glances[range] }
        return nil
    }

    private var header: some View {
        Button { isExpanded.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                Text("Models").fontWeight(.semibold)
                Spacer()
                if let glance {
                    Text("\(usd(glance.total)) · \(range.caption)").foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("OpenRouter models")
        .accessibilityValue([
            isExpanded ? "Expanded" : "Collapsed",
            glance.map { "\(usd($0.total)), \(range.caption)" },
        ].compactMap { $0 }.joined(separator: ", "))
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            Text("Loading model activity…").foregroundStyle(.secondary)
        case .missingKey:
            message("Needs a management key", "Set OPENROUTER_MANAGEMENT_KEY with activity read access, then restart the app.")
        case .denied:
            message("Access denied", "Check the management key’s activity read permission.")
            Button("Try again", action: retry).controlSize(.small)
        case .failed:
            message("Couldn’t load model activity", "Today’s spend and balance above are not affected.")
            Button("Try again", action: retry).controlSize(.small)
        case .loaded:
            Picker("Model usage range", selection: $range) {
                ForEach(OpenRouterModelGlance.Range.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fillsWidth()
            if let glance { list(glance) }
        }
    }

    @ViewBuilder private func list(_ glance: OpenRouterModelGlance) -> some View {
        if glance.rows.isEmpty {
            message("No model activity", "No OpenRouter usage on these days.")
        }
        ForEach(glance.rows) { modelRow($0) }
        HStack {
            if glance.moreCount > 0 {
                Text("\(glance.moreCount) more · \(usd(glance.moreCredits))").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open in Dashboard") {
                let route = DashboardRoute(provider: .openrouter, range: range == .days30 ? .days30 : .days7)
                Task { try? await route.open() }
            }
            .buttonStyle(.link)
            .font(.caption2)
        }
        Text("\(coverage(glance.dates)) UTC · today appears tomorrow").foregroundStyle(.secondary)
    }

    private func modelRow(_ row: OpenRouterModelGlance.Row) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text("\(Text(row.vendor).foregroundStyle(.secondary))\(row.name)")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Text(usd(row.credits)).fixedSize()
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    // Teal, as in the Dashboard: green, yellow and red mean quota left here.
                    Capsule().fill(.teal).frame(width: proxy.size.width * row.share)
                }
            }
            .frame(height: 3)
        }
        .help(row.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.id), \(usd(row.credits)), \(row.share.formatted(.percent.precision(.fractionLength(0)))) of spend")
    }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.semibold)
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func coverage(_ dates: [String]) -> String {
        let ends = dates.count > 1 ? [dates.first, dates.last] : [dates.last]
        return ends.compactMap { $0 }
            .map { DashboardRange.date(forKey: $0).formatted(.dateTime.month(.abbreviated).day()) }
            .joined(separator: " – ")
    }

    private func usd(_ value: Decimal) -> String {
        if value > 0, value < 0.01 { return "<$0.01" }
        return value.formatted(.currency(code: "USD"))
    }
}

private extension View {
    /// Stretches a segmented picker across the row. Before macOS 26 it keeps its own width.
    @ViewBuilder func fillsWidth() -> some View {
        if #available(macOS 26, *) {
            buttonSizing(.flexible)
        } else {
            self
        }
    }
}
