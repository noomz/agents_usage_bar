import SwiftUI

struct OpenRouterModelsView: View {
    let loader: OpenRouterActivity
    let range: StatsRange
    let utcToday: String
    /// The loaded activity, shared with the charts above so both show the same response.
    @Binding var loaded: OpenRouterBreakdown?

    private enum LoadState {
        case loading
        case loaded(OpenRouterBreakdown)
        case failed(String)
    }

    @State private var state = LoadState.loading
    @State private var refresh = 0
    @State private var handledRefresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                DashboardNote("Management key scope · Last 30 completed UTC days only")
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { refresh += 1 }
                    .controlSize(.small)
                    .disabled(isLoading)
            }
            switch state {
            case .loading:
                ProgressView("Loading model activity…").controlSize(.small)
            case .failed(let message):
                Text(message).foregroundStyle(.secondary)
            case .loaded(let summary):
                content(summary)
            }
        }
        .monospacedDigit()
        .task(id: range.keys + [utcToday, String(refresh)]) {
            state = .loading
            let force = refresh != handledRefresh
            handledRefresh = refresh
            do {
                let summary = try await loader.breakdown(range: range, refresh: force)
                if !Task.isCancelled {
                    state = .loaded(summary)
                    loaded = summary
                }
            } catch {
                guard !Task.isCancelled else { return }
                loaded = nil
                if let http = error as? HTTPError, [401, 403].contains(http.status) {
                    state = .failed("Access denied. Check the management key’s activity read permission.")
                } else {
                    state = .failed("Couldn’t load OpenRouter activity. Refresh to retry.")
                }
            }
        }
    }

    private var isLoading: Bool {
        if case .loading = state { return true }
        return false
    }

    @ViewBuilder private func content(_ summary: OpenRouterBreakdown) -> some View {
        if let first = summary.dates.first, let last = summary.dates.last {
            DashboardNote("\(first) to \(last) UTC · \(summary.dates.count) of \(range.keys.count) selected dates")
            if summary.models.isEmpty {
                Text("No model activity reported for these dates.").foregroundStyle(.secondary)
            } else {
                let totals = summary.totals
                Text("\(usd(totals.credits)) credits · \((totals.input + totals.output).formatted()) tokens · \(usd(totals.byok)) external BYOK")
                    .font(.callout.bold())
                ForEach(summary.models) { model in
                    modelRow(model, total: totals.credits)
                }
            }
        } else {
            DashboardNote("No completed UTC day in this range. Today’s model usage is not available yet.")
        }
    }

    private func modelRow(_ model: OpenRouterBreakdown.Model, total: Decimal) -> some View {
        let values = model.totals
        let share = total > 0 ? NSDecimalNumber(decimal: values.credits / total).doubleValue : 0
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(count(values.cached)) cached · \(count(values.reasoning)) reasoning")
                ForEach(model.providers.keys.sorted(), id: \.self) { name in
                    if let part = model.providers[name] {
                        Text("\(name) · \(count(part.requests)) requests · \(usd(part.credits)) credits · \(usd(part.byok)) BYOK")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.caption)
            .padding(.top, 4)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(model.id).fontWeight(.medium).textSelection(.enabled)
                    Spacer()
                    Text(usd(values.credits)).bold()
                }
                ProgressView(value: share).tint(.teal).accessibilityLabel("Share of credit spend")
                Text("\(count(values.requests)) requests · \(values.input.formatted()) in · \(values.output.formatted()) out")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(model.id), \(usd(values.credits)), \(share.formatted(.percent.precision(.fractionLength(0...1)))) of credit spend, \(count(values.requests)) requests, \(values.input.formatted()) in, \(values.output.formatted()) out")
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func count(_ value: Int?) -> String { value?.formatted() ?? "—" }

    private func usd(_ value: Decimal?) -> String {
        guard let value else { return "—" }
        if value > 0 && value < 0.000001 { return "<$0.000001" }
        return value.formatted(.currency(code: "USD").precision(.fractionLength(2...6)))
    }
}
