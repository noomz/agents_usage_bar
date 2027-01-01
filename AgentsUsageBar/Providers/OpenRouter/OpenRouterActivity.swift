import Foundation

/// Each registry owns one loader, scoped to its configured endpoint and management key.
public actor OpenRouterActivity {
    /// How long a response without yesterday's rows is reused. OpenRouter can publish a day
    /// some time after UTC midnight, and an account with no usage never gets rows.
    static let incompleteReuse: TimeInterval = 15 * 60

    private let clock: any Clock
    private let utc: DayKeyOwner
    private let fetch: @Sendable () async throws -> OpenRouterActivityResponse
    private var cached: (day: String, fetchedAt: Date, response: OpenRouterActivityResponse)?
    private var pending: (day: String, task: Task<OpenRouterActivityResponse, Error>)?

    init(clock: any Clock, fetch: @escaping @Sendable () async throws -> OpenRouterActivityResponse) {
        self.clock = clock
        utc = DayKeyOwner(clock: clock, timeZone: TimeZone(identifier: OpenRouterBackfillSource.timeZone)!)
        self.fetch = fetch
    }

    func breakdown(range: StatsRange, refresh: Bool) async throws -> OpenRouterBreakdown {
        let day = utc.today()
        let response = try await load(day: day, refresh: refresh)
        return OpenRouterBreakdown(response: response, range: range, utcToday: day)
    }

    func glances() async throws -> [OpenRouterModelGlance.Range: OpenRouterModelGlance] {
        let day = utc.today()
        return OpenRouterModelGlance.all(response: try await load(day: day, refresh: false), utcToday: day)
    }

    func load(refresh: Bool = false) async throws -> OpenRouterActivityResponse {
        try await load(day: utc.today(), refresh: refresh)
    }

    private func load(day: String, refresh: Bool) async throws -> OpenRouterActivityResponse {
        if let pending, pending.day == day { return try await pending.task.value }
        if !refresh, let cached, cached.day == day, isReusable(cached.response, fetchedAt: cached.fetchedAt, day: day) {
            return cached.response
        }
        cached = nil
        let task = Task { try await fetch() }
        pending = (day, task)
        defer { if pending?.task == task { pending = nil } }
        let response = try await task.value
        if pending?.task == task { cached = (day, clock.now(), response) }
        return response
    }

    private func isReusable(_ response: OpenRouterActivityResponse, fetchedAt: Date, day: String) -> Bool {
        let yesterday = utc.key(day, addingDays: -1)
        return response.data.contains { $0.date == yesterday }
            || clock.now().timeIntervalSince(fetchedAt) < Self.incompleteReuse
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

    private static let unknownModel = "Unknown model"

    /// The range asked for, so a view never draws it against another one.
    let range: StatsRange
    let dates: [String]
    let totals: Totals
    let models: [Model]
    /// Each covered day's totals by model id. A day without activity has no entry.
    let days: [String: [String: Totals]]

    init(response: OpenRouterActivityResponse, range: StatsRange, utcToday: String) {
        self.range = range
        let utc = DayKeyOwner(timeZone: .gmt)
        let oldest = utc.key(utcToday, addingDays: -OpenRouterBackfillSource.reach) ?? utcToday
        dates = range.keys.filter { $0 >= oldest && $0 < utcToday }
        let selected = Set(dates)
        let rows = response.data.filter { selected.contains($0.date) }
        totals = Totals(rows)
        days = Dictionary(grouping: rows, by: \.date).mapValues { items in
            Dictionary(grouping: items, by: { $0.model ?? Self.unknownModel }).mapValues(Totals.init)
        }
        models = Dictionary(grouping: rows, by: { $0.model ?? Self.unknownModel }).map { name, items in
            let providers = Dictionary(grouping: items, by: { $0.providerName ?? "Unknown provider" })
            return Model(id: name, totals: Totals(items), providers: providers.mapValues(Totals.init))
        }.sorted {
            if $0.totals.credits == $1.totals.credits { return $0.id < $1.id }
            return $0.totals.credits > $1.totals.credits
        }
    }
}
