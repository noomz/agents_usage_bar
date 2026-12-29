import Testing
import Foundation
@testable import AgentsUsageBar

@Suite("OpenRouterBackfillSourceTests")
struct OpenRouterBackfillSourceTests {

    /// Synthetic `/activity` body: two models on one UTC day, one on another, and a day
    /// outside the asked keys.
    private static let activityJSON = """
    {"data": [
      {"date": "2026-10-20", "model": "vendor/model-a", "model_permaslug": "vendor/model-a-1",
       "endpoint_id": "00000000-0000-0000-0000-000000000001", "provider_name": "Vendor",
       "usage": 0.1, "byok_usage_inference": 5, "requests": 2,
       "prompt_tokens": 100, "completion_tokens": 50, "reasoning_tokens": 10, "cached_tokens": 0},
      {"date": "2026-10-20 00:00:00", "model": "vendor/model-b", "model_permaslug": "vendor/model-b-1",
       "endpoint_id": "00000000-0000-0000-0000-000000000002", "provider_name": "Second",
       "usage": 0.2, "byok_usage_inference": 0, "requests": 1,
       "prompt_tokens": 200, "completion_tokens": 25, "reasoning_tokens": 0, "cached_tokens": 0},
      {"date": "2026-10-18", "model": "vendor/model-a", "model_permaslug": "vendor/model-a-1",
       "endpoint_id": "00000000-0000-0000-0000-000000000001", "provider_name": "Vendor",
       "usage": 9, "byok_usage_inference": 0, "requests": 1,
       "prompt_tokens": 1, "completion_tokens": 1, "reasoning_tokens": 0, "cached_tokens": 0}
    ]}
    """

    private static func decoded() throws -> OpenRouterActivityResponse {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(OpenRouterActivityResponse.self, from: Data(activityJSON.utf8))
    }

    private static func source(at iso: String) throws -> OpenRouterBackfillSource {
        let response = try decoded()
        let now = ISO8601DateFormatter().date(from: iso)!
        return OpenRouterBackfillSource(clock: VirtualClock(fixed: now)) { response }
    }

    @Test("holds only completed UTC days among the last 30, whatever the local date (V63)")
    func holdsCompletedUTCDays() throws {
        // 03:00 on 2026-10-22 in Bangkok is still 2026-10-21 in UTC, which is in progress.
        let source = try Self.source(at: "2026-10-21T20:00:00Z")
        #expect(!source.holds("2026-10-21"))
        #expect(source.holds("2026-10-20"))
        #expect(source.holds("2026-09-21"))
        #expect(!source.holds("2026-09-20"))
    }

    @Test("Date-only and midnight timestamp rows contribute to the same UTC day (V13, V30)")
    func sumsPerUTCDay() async throws {
        let source = try Self.source(at: "2026-10-22T12:00:00Z")
        let records = try await source.records(for: ["2026-10-19", "2026-10-20"])

        #expect(records["2026-10-20"] == DayRecord(
            provider: .openrouter, timeZone: "UTC", tokens: 375, costUSD: Money(Decimal(string: "0.3")!),
            costEstimated: false, origin: .backfilled))
        #expect(records["2026-10-19"] == DayRecord(
            provider: .openrouter, timeZone: "UTC", tokens: 0, costUSD: Money(0), origin: .backfilled))
        #expect(records["2026-10-18"] == nil)
    }

    @Test("lists one metered default account, as the live poll does (I6, V62)")
    func meteredDefaultAccount() async throws {
        let accounts = await (try Self.source(at: "2026-10-22T12:00:00Z")).accounts()
        #expect(accounts.map(\.name) == [DayAccount.defaultKey])
        #expect(accounts.first?.accountInfo?.billingModel == .metered)
    }

    @Test("Models combine days and endpoints, excluding today and external spend")
    func breakdown() throws {
        let data = Self.activityJSON.replacingOccurrences(of: "vendor/model-b", with: "vendor/model-a")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(OpenRouterActivityResponse.self, from: Data(data.utf8))
        let range = DashboardRange.days90.statsRange(today: "2026-10-21")
        let summary = OpenRouterBreakdown(response: response, range: range, utcToday: range.today)
        #expect(summary.dates.count == 30)
        #expect(summary.dates.first == "2026-09-21")
        #expect(summary.dates.last == "2026-10-20")
        #expect(summary.models.count == 1)
        let model = try #require(summary.models.first)
        #expect(model.providers["Second"]?.requests == 1)
        #expect(model.providers["Vendor"]?.requests == 3)
        #expect(model.totals.credits == Decimal(string: "9.3"))
        #expect(model.totals.byok == 5)
        #expect(model.totals.input + model.totals.output == 377)
        #expect(model.totals.reasoning == 10)
        let prior = OpenRouterBreakdown(response: response, range: range, utcToday: "2026-10-20")
        #expect(prior.totals.credits == 9)
    }

    @Test("Incomplete activity still reports credits without inventing request counts")
    func incomplete() throws {
        let json = #"{"data":[{"date":"2026-10-20","usage":0,"prompt_tokens":10,"completion_tokens":5}]}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(OpenRouterActivityResponse.self, from: Data(json.utf8))
        let range = DashboardRange.days7.statsRange(today: "2026-10-21")
        let summary = OpenRouterBreakdown(response: response, range: range, utcToday: range.today)
        #expect(summary.models.first?.id == "Unknown model")
        #expect(summary.totals.requests == nil)
        #expect(summary.totals.credits == 0)
        #expect(summary.totals.input == 10)
    }

    private actor Requests {
        var count = 0
        private var denial: Int?

        func setDenial(_ status: Int?) { denial = status }

        func fetch() throws -> OpenRouterActivityResponse {
            count += 1
            if let denial { throw HTTPError(status: denial) }
            return try OpenRouterBackfillSourceTests.decoded()
        }
    }

    @Test("Retry after denial, reuse successful activity and allow manual refresh")
    func cache() async throws {
        let requests = Requests()
        let loader = OpenRouterActivity(clock: SystemClock()) { try await requests.fetch() }
        await requests.setDenial(403)
        await #expect(throws: HTTPError.self) { try await loader.load() }
        await requests.setDenial(nil)
        async let first = loader.load()
        async let second = loader.load()
        _ = try await (first, second)
        _ = try await loader.load()
        #expect(await requests.count == 2)
        _ = try await loader.load(refresh: true)
        #expect(await requests.count == 3)
    }

    @Test("A denied refresh cannot restore cached activity on a later read", arguments: [401, 403])
    func revokedAccess(status: Int) async throws {
        let requests = Requests()
        let loader = OpenRouterActivity(clock: SystemClock()) { try await requests.fetch() }
        _ = try await loader.load()
        await requests.setDenial(status)
        await #expect(throws: HTTPError(status: status)) { try await loader.load(refresh: true) }
        await #expect(throws: HTTPError(status: status)) { try await loader.load() }
    }

    @Test("Manual refresh includes a newly completed UTC day before the next dashboard poll")
    func refreshAtMidnight() async throws {
        var now = try #require(ISO8601DateFormatter().date(from: "2026-10-20T23:59:59Z"))
        let loader = OpenRouterActivity(clock: VirtualClock { now }) { try Self.decoded() }
        let range = StatsRange(keys: ["2026-10-20"], today: "2026-10-20")
        let before = try await loader.breakdown(range: range, refresh: false)
        #expect(before.dates.isEmpty)
        now.addTimeInterval(1)
        let after = try await loader.breakdown(range: range, refresh: true)
        #expect(after.dates == range.keys)
        #expect(after.totals.credits == Decimal(string: "0.3"))
    }

    @Test("Dashboard reuses the response history fetched until UTC midnight")
    func rollover() async throws {
        var now = try #require(ISO8601DateFormatter().date(from: "2026-10-21T23:59:59Z"))
        let clock = VirtualClock { now }
        let requests = Requests()
        let loader = OpenRouterActivity(clock: clock) { try await requests.fetch() }
        let history = OpenRouterBackfillSource(clock: clock, activity: loader)
        let records = try await history.records(for: ["2026-10-20"])
        let range = StatsRange(keys: ["2026-10-20"], today: "2026-10-21")
        let summary = try await loader.breakdown(range: range, refresh: false)
        #expect(records["2026-10-20"]?.costUSD == Money(summary.totals.credits))
        #expect(summary.models.map(\.id) == ["vendor/model-b", "vendor/model-a"])
        #expect(await requests.count == 1)
        now.addTimeInterval(1)
        _ = try await loader.load()
        #expect(await requests.count == 2)
    }

    @Test("History fetches again when the dashboard cached a response before a day was published (V29)")
    func latePublishedDay() async throws {
        let requests = Requests()
        let clock = VirtualClock(fixed: try #require(ISO8601DateFormatter().date(from: "2026-10-21T17:00:00Z")))
        let loader = OpenRouterActivity(clock: clock) {
            let response = try await requests.fetch()
            return await requests.count == 1 ? OpenRouterActivityResponse(data: []) : response
        }
        #expect(try await loader.load().data.isEmpty)
        let history = OpenRouterBackfillSource(clock: clock, activity: loader)
        #expect(try await history.records(for: ["2026-10-20"])["2026-10-20"]?.tokens == 375)
    }

    @Test("reach is 30 days (V28)")
    func reach() async throws {
        #expect(await (try Self.source(at: "2026-10-22T12:00:00Z")).reachDays() == 30)
    }
}
