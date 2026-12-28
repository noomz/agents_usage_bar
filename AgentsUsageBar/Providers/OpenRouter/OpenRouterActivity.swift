import Foundation

/// Each registry owns one loader, scoped to its configured endpoint and management key.
public actor OpenRouterActivity {
    private let utc: DayKeyOwner
    private let fetch: @Sendable () async throws -> OpenRouterActivityResponse
    private var cached: (day: String, response: OpenRouterActivityResponse)?
    private var pending: (day: String, task: Task<OpenRouterActivityResponse, Error>)?

    init(clock: any Clock, fetch: @escaping @Sendable () async throws -> OpenRouterActivityResponse) {
        utc = DayKeyOwner(clock: clock, timeZone: TimeZone(identifier: OpenRouterBackfillSource.timeZone)!)
        self.fetch = fetch
    }

    func breakdown(range: StatsRange, refresh: Bool) async throws -> OpenRouterBreakdown {
        let day = utc.today()
        let response = try await load(day: day, refresh: refresh)
        return OpenRouterBreakdown(response: response, range: range, utcToday: day)
    }

    func load(refresh: Bool = false) async throws -> OpenRouterActivityResponse {
        try await load(day: utc.today(), refresh: refresh)
    }

    private func load(day: String, refresh: Bool) async throws -> OpenRouterActivityResponse {
        if let pending, pending.day == day { return try await pending.task.value }
        if !refresh, let cached, cached.day == day { return cached.response }
        cached = nil
        let task = Task { try await fetch() }
        pending = (day, task)
        defer { if pending?.task == task { pending = nil } }
        let response = try await task.value
        if pending?.task == task { cached = (day, response) }
        return response
    }
}

struct OpenRouterBreakdown {
    typealias Row = OpenRouterActivityResponse.Item

    struct Totals {
        var credits: Decimal = 0
        var input = 0
        var output = 0
        var requests: Int? = 0
        var cached: Int? = 0
        var reasoning: Int? = 0
        var byok: Decimal? = 0

        init(_ rows: [Row]) {
            for row in rows {
                credits += row.usage
                input += row.promptTokens
                output += row.completionTokens
                requests = requests.flatMap { sum in row.requests.map { sum + $0 } }
                cached = cached.flatMap { sum in row.cachedTokens.map { sum + $0 } }
                reasoning = reasoning.flatMap { sum in row.reasoningTokens.map { sum + $0 } }
                byok = byok.flatMap { sum in row.byokUsageInference.map { sum + $0 } }
            }
        }
    }

    struct Model: Identifiable {
        let id: String
        let totals: Totals
        let providers: [String: Totals]
    }

    let dates: [String]
    let totals: Totals
    let models: [Model]

    init(response: OpenRouterActivityResponse, range: StatsRange, utcToday: String) {
        let utc = DayKeyOwner(timeZone: .gmt)
        let oldest = utc.key(utcToday, addingDays: -OpenRouterBackfillSource.reach) ?? utcToday
        dates = range.keys.filter { $0 >= oldest && $0 < utcToday }
        let selected = Set(dates)
        let rows = response.data.filter { selected.contains($0.date) }
        totals = Totals(rows)
        models = Dictionary(grouping: rows, by: { $0.model ?? "Unknown model" }).map { name, items in
            let providers = Dictionary(grouping: items, by: { $0.providerName ?? "Unknown provider" })
            return Model(id: name, totals: Totals(items), providers: providers.mapValues(Totals.init))
        }.sorted {
            if $0.totals.credits == $1.totals.credits { return $0.id < $1.id }
            return $0.totals.credits > $1.totals.credits
        }
    }
}
