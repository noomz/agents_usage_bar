import Foundation
import Testing
@testable import AgentsUsageBar

/// SPEC V26, V54, V56 — provider detail.
@Suite("DashboardProviderDetail")
struct DashboardProviderDetailTests {
    private static let today = "2026-10-25"
    private static let days = SyntheticHistory.days(endingAt: today, count: 40)
    private static let range = DashboardRange.thisMonth.statsRange(today: today)

    private func detail(
        _ id: ProviderID, account: String? = nil, days: [DayFile] = Self.days
    ) -> DashboardProviderDetail {
        DashboardProviderDetail(id: id, days: days, range: Self.range, account: account)
    }

    private func record(_ id: ProviderID, _ key: String, in days: [DayFile] = Self.days) -> DayRecord? {
        days.first { $0.date == key }?.records.first { $0.provider == id }
    }

    @Test("the first tab is named by billing model; local runtimes show presence (V54, V56)")
    func tabTitles() {
        #expect(detail(.openrouter).costTabTitle == "Spend")
        #expect(detail(.claude).costTabTitle == "Value")
        #expect(detail(.codex).costTabTitle == "Spend & value")
        #expect(detail(.ollama).costTabTitle == "Presence")
        #expect(detail(.ollama).costPoints.isEmpty)
    }

    @Test("a mixed provider draws spend and value as two series with separate totals (V26, V54)")
    func mixedNeverSummed() {
        let day = DayFile(date: Self.today, timeZone: "UTC", records: [DayRecord(
            provider: .codex, tokens: 1_000, costUSD: Money(5), costEstimated: true,
            accounts: [
                DayAccount(key: "m", label: "m", billingModel: .metered, costUSD: Money(2)),
                DayAccount(key: "s", label: "s", billingModel: .subscription, plan: "plus", costUSD: Money(3)),
            ],
            origin: .observed)])
        let mixed = detail(.codex, days: [day])
        #expect(mixed.stats.spend.amount == 2)
        #expect(mixed.stats.value.amount == 3)
        #expect(mixed.costPoints.map(\.series) == [.spend, .value])
        #expect(mixed.costPoints.map(\.amount) == [2, 3])
        #expect(mixed.costPoints.allSatisfy { $0.estimated })
    }

    @Test("a mixed record without per-account cost has unknown spend and value, never split (V9, V26)")
    func mixedWithoutAccountCost() {
        let codex = detail(.codex)
        #expect(codex.costPoints.isEmpty)
        #expect(codex.stats.spend.amount == nil)
        #expect(codex.stats.spend.incomplete)
    }

    @Test("the account picker narrows cost, quota, and tokens to one account (V54)")
    func narrowToAccount() {
        let all = detail(.claude)
        let work = detail(.claude, account: "work-demo")
        #expect(work.account == "work-demo")
        #expect(all.accounts.map(\.key) == ["work-demo", "default"])
        #expect(work.shownAccounts.map(\.key) == ["work-demo"])
        // Claude reports cost per account; the record's own cost is the sum.
        let accountSum = Self.range.keys.compactMap { key in
            record(.claude, key)?.accounts.first { $0.key == "work-demo" }?.costUSD?.amount
        }.reduce(Decimal(0), +)
        #expect(work.stats.value.amount == accountSum)
        #expect(work.stats.value.amount != all.stats.value.amount)
        // Only the 5h window is on the account.
        #expect(all.quotaWindows == ["5h", "7d"])
        #expect(work.quotaWindows == ["5h"])
        // Two accounts on the record: tokens are not per account.
        #expect(work.tokenPoints.isEmpty)
        #expect(work.tokens.total == nil)
        #expect(all.tokens.total != nil)
    }

    @Test("narrowing a mixed provider to its metered account leaves spend unknown (V9)")
    func narrowMixedToMetered() {
        let metered = detail(.codex, account: "a1b2c3d4e5f6")
        #expect(metered.stats.kind == .metered)
        #expect(metered.costTabTitle == "Spend")
        #expect(metered.stats.spend.amount == nil)
        #expect(metered.stats.spend.incomplete)
    }

    @Test("a record's only account keeps the record's totals")
    func singleAccount() {
        let all = detail(.openrouter)
        let only = detail(.openrouter, account: "default")
        #expect(only.stats.spend == all.stats.spend)
        #expect(only.tokens.total == all.tokens.total)
        #expect(only.costPoints == all.costPoints)
    }

    @Test("an account not seen in range is dropped, and views show the newest label (V22)")
    func accountsAndLabels() {
        var days = Self.days
        let last = days.count - 1
        let index = days[last].records.firstIndex { $0.provider == .codex }!
        days[last].records[index].accounts[1].label = "plus-renamed"
        let codex = detail(.codex, account: "missing", days: days)
        #expect(codex.account == nil)
        #expect(codex.accounts.first { $0.key == "f6e5d4c3b2a1" }?.label == "plus-renamed")
    }

    @Test("a missing record is a no-data band; a recorded day without quota is not (V56, V64)")
    func gapsAndNoValue() {
        let claudeGaps = Self.range.keys.filter { record(.claude, $0) == nil }
        #expect(!claudeGaps.isEmpty)
        #expect(detail(.claude).gapKeys == claudeGaps)

        let codex = detail(.codex)
        let backfilled = Self.range.keys.filter { record(.codex, $0)?.origin == .backfilled }
        #expect(!backfilled.isEmpty)
        #expect(codex.gapKeys.isEmpty)
        #expect(Set(codex.quotaBars("5h").map(\.key)).isDisjoint(with: backfilled))
        #expect(codex.quotaBars("5h").count == Self.range.keys.count - backfilled.count)
    }

    @Test("quota bars run from end of day to the peak (V54)")
    func quotaBars() {
        let key = Self.range.keys.first { record(.claude, $0) != nil }!
        let quota = record(.claude, key)!.quota["5h"]!
        let bar = detail(.claude).quotaBars("5h").first { $0.key == key }!
        #expect(bar.peak == quota.peak)
        #expect(bar.endOfDay == quota.endOfDay)
    }

    @Test("events are the provider's in range, newest first; an account keeps provider-level events (V54)")
    func events() {
        var days = Self.days
        let last = days.count - 1
        let base = Date(timeIntervalSince1970: 1_793_000_000)
        days[last].events += [
            UsageEvent(time: base, provider: .claude, kind: .band95, window: "5h", account: "default",
                       fraction: 0.95, notified: false),
            UsageEvent(time: base.addingTimeInterval(60), provider: .claude, kind: .band95, window: "5h",
                       account: "work-demo", fraction: 0.95, notified: true),
            UsageEvent(time: base, provider: .openrouter, kind: .authLost, fraction: 0, notified: true),
        ]
        let all = detail(.claude, days: days)
        #expect(all.events.allSatisfy { $0.provider == .claude })
        #expect(all.events.map(\.time) == all.events.map(\.time).sorted(by: >))
        let monthEvents = days.filter { Self.range.keys.contains($0.date) }.flatMap(\.events)
        #expect(all.events.count == monthEvents.count { $0.provider == .claude })

        let work = detail(.claude, account: "work-demo", days: days)
        #expect(!work.events.contains { $0.account == "default" })
        #expect(work.events.contains { $0.account == "work-demo" })
        #expect(work.events.contains { $0.account == nil })
    }

    private func claudeDay(_ key: String, origin: RecordOrigin = .observed, work: Decimal?, personal: Decimal?, cost: Decimal) -> DayFile {
        DayFile(date: key, timeZone: "UTC", records: [DayRecord(
            provider: .claude, tokens: 1_000, costUSD: Money(cost), costEstimated: true,
            // Real shape (V69): the record keys `<label> <window>`, each account its bare window.
            quota: ["work-demo 5h": QuotaDay(peak: 0.9, endOfDay: 0.2), "default 5h": QuotaDay(peak: 0.4, endOfDay: 0.1)],
            accounts: [
                DayAccount(key: "work-demo", label: "work-demo", billingModel: .subscription, costUSD: work.map(Money.init),
                           quota: ["5h": QuotaDay(peak: 0.9, endOfDay: 0.2)]),
                DayAccount(key: "default", label: "default", billingModel: .subscription, costUSD: personal.map(Money.init),
                           quota: ["5h": QuotaDay(peak: 0.4, endOfDay: 0.1)]),
            ],
            origin: origin)])
    }

    @Test("split stacks value by account, backfilled days unattributed (V54, V62, V68)")
    func splitCost() {
        let days = [
            claudeDay("2026-10-24", origin: .backfilled, work: nil, personal: nil, cost: 9),
            claudeDay(Self.today, work: 5, personal: 2, cost: 7),
        ]
        let split = DashboardProviderDetail(id: .claude, days: days, range: Self.range, split: true)
        #expect(split.split)
        let points = split.costPoints
        #expect(points.map(\.part) == [.unattributed, .account("work-demo"), .account("default")])
        #expect(points.map(\.amount) == [9, 5, 2])
        #expect(points.allSatisfy { $0.series == .value })
        #expect(points.first?.backfilled == true)
        #expect(split.label(.account("work-demo")) == "work-demo")
        // No account tokens here: each day's tokens are one unattributed part (V68).
        #expect(split.tokenPoints.map(\.part) == [.unattributed, .unattributed])
        // Split totals match All: nothing is lost or prorated.
        let all = DashboardProviderDetail(id: .claude, days: days, range: Self.range)
        #expect(all.costPoints.map(\.amount).reduce(0, +) == points.map(\.amount).reduce(0, +))
        #expect(all.costPoints.allSatisfy { $0.part == .whole })
    }

    @Test("split draws one quota bar per account per day (V54, V68)")
    func splitQuota() {
        let days = [claudeDay(Self.today, work: 5, personal: 2, cost: 7)]
        let split = DashboardProviderDetail(id: .claude, days: days, range: Self.range, split: true)
        #expect(split.quotaWindows == ["5h"])
        let bars = split.quotaBars("5h")
        #expect(bars.map(\.account) == ["work-demo", "default"])
        #expect(bars.map(\.peak) == [0.9, 0.4])
    }

    @Test("split takes window names from account quota, not the record's (V69)")
    func splitWindowsFromAccounts() {
        let days = [DayFile(date: Self.today, timeZone: "UTC", records: [DayRecord(
            provider: .codex, quota: ["quota": QuotaDay(peak: 0.5, endOfDay: 0.2)],
            accounts: [
                DayAccount(key: "a", label: "a", billingModel: .subscription,
                           quota: ["primary": QuotaDay(peak: 0.3, endOfDay: 0.1), "secondary": QuotaDay(peak: 0.6, endOfDay: 0.6)]),
                DayAccount(key: "b", label: "b", billingModel: .subscription,
                           quota: ["primary": QuotaDay(peak: 0.7, endOfDay: 0.2)]),
            ],
            origin: .observed)])]
        let split = DashboardProviderDetail(id: .codex, days: days, range: Self.range, split: true)
        #expect(split.quotaWindows == ["primary", "secondary"])
        #expect(split.quotaBars("primary").map(\.account) == ["a", "b"])
        #expect(split.quotaBars("secondary").map(\.peak) == [0.6])
        #expect(DashboardProviderDetail(id: .codex, days: days, range: Self.range).quotaWindows == ["quota"])
    }

    @Test("split needs every account shown and more than one seen (V68)")
    func splitOnlyWithSeveralAccounts() {
        #expect(!detail(.claude, account: "work-demo").split)
        #expect(!DashboardProviderDetail(id: .claude, days: Self.days, range: Self.range, account: "work-demo", split: true).split)
        let lone = [DayFile(date: Self.today, timeZone: "UTC", records: [DayRecord(
            provider: .codex, costUSD: Money(4),
            accounts: [DayAccount(key: "a1b2c3d4e5f6", label: "plus", billingModel: .metered)], origin: .observed)])]
        let codex = DashboardProviderDetail(id: .codex, days: lone, range: Self.range, split: true)
        #expect(!codex.split)
        #expect(codex.costPoints.map(\.part) == [.whole])
    }


    @Test("split stacks tokens by account; a lone account takes the day; a pre-T38 day is unattributed; totals match (V68)")
    func splitTokens() {
        let accounts = [
            DayAccount(key: "work-demo", label: "work-demo", billingModel: .subscription, tokens: 70),
            DayAccount(key: "default", label: "default", billingModel: .subscription, tokens: 20),
        ]
        let days = [
            // Recorded before account tokens existed.
            DayFile(date: "2026-10-23", timeZone: "UTC", records: [DayRecord(
                provider: .claude, tokens: 50, accounts: accounts.map { var a = $0; a.tokens = nil; return a },
                origin: .observed)]),
            // A lone account takes the record's tokens.
            DayFile(date: "2026-10-24", timeZone: "UTC", records: [DayRecord(
                provider: .claude, tokens: 40, accounts: [accounts[0]], origin: .observed)]),
            DayFile(date: Self.today, timeZone: "UTC", records: [DayRecord(
                provider: .claude, tokens: 100, accounts: accounts, origin: .observed)]),
        ]
        let split = DashboardProviderDetail(id: .claude, days: days, range: Self.range, split: true)
        #expect(split.tokenPoints.map(\.part) == [
            .unattributed, .account("work-demo"), .account("work-demo"), .account("default"), .unattributed,
        ])
        #expect(split.tokenPoints.map(\.tokens) == [50, 40, 70, 20, 10])
        let all = DashboardProviderDetail(id: .claude, days: days, range: Self.range)
        #expect(all.tokenPoints.map(\.tokens).reduce(0, +) == split.tokenPoints.map(\.tokens).reduce(0, +))
        // One account narrows Tokens to its own (V54, V9).
        let work = DashboardProviderDetail(id: .claude, days: days, range: Self.range, account: "work-demo")
        #expect(work.tokenPoints.map(\.tokens) == [40, 70])
    }

    @Test("OpenRouter days stack the range's top models and the rest; a day without activity stays whole")
    func splitByModel() throws {
        let rows = (1...7).map { #"{"date": "2026-10-24", "model": "v/m\#($0)", "usage": \#($0), "prompt_tokens": \#($0), "completion_tokens": 1}"# }
            + [#"{"date": "2026-10-23", "model": "v/m1", "usage": 0.5, "prompt_tokens": 2, "completion_tokens": 0}"#]
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(
            OpenRouterActivityResponse.self, from: Data("{\"data\": [\(rows.joined(separator: ","))]}".utf8))
        let range = StatsRange(keys: ["2026-10-23", "2026-10-24", "2026-10-25"], today: "2026-10-25")
        let days = range.keys.map {
            DayFile(date: $0, timeZone: "UTC", records: [DayRecord(
                provider: .openrouter, costUSD: Money(9), accounts: [DayAccount(key: "default", label: "default", billingModel: .metered)],
                origin: .observed)])
        }
        let split = DashboardProviderDetail(
            id: .openrouter, days: days, range: range,
            models: OpenRouterBreakdown(response: response, range: range, utcToday: "2026-10-25"))
        #expect(split.modelLegend == ["v/m7", "v/m6", "v/m5", "v/m4", "v/m3"].map { .model($0) } + [.otherModels])
        #expect(split.costPoints.map(\.part) == [.otherModels] + split.modelLegend + [.unattributed])
        #expect(split.costPoints.map(\.amount) == [0.5, 7, 6, 5, 4, 3, 3, 9])
        #expect(split.tokenPoints.map(\.tokens) == [2, 8, 7, 6, 5, 4, 5])

        let plain = DashboardProviderDetail(id: .openrouter, days: days, range: range)
        #expect(plain.costPoints.map(\.part) == [.whole, .whole, .whole])

        let activity = OpenRouterBreakdown(response: response, range: range, utcToday: "2026-10-25")
        let noHistory = DashboardProviderDetail(id: .openrouter, days: [], range: range, models: activity)
        #expect(noHistory.costPoints == split.costPoints.dropLast())
        #expect(noHistory.usageGapKeys == ["2026-10-25"])
        #expect(noHistory.gapKeys == range.keys)

        let localToday = StatsRange(keys: ["2026-10-23", "2026-10-24"], today: "2026-10-24")
        let westOfUTC = DashboardProviderDetail(
            id: .openrouter, days: days, range: localToday,
            models: OpenRouterBreakdown(response: response, range: localToday, utcToday: "2026-10-25"))
        #expect(westOfUTC.costPoints.last?.part == .unattributed)
        #expect(westOfUTC.costPoints.last?.amount == 9)

        let otherRange = StatsRange(keys: ["2026-10-24", "2026-10-25"], today: "2026-10-25")
        let stale = DashboardProviderDetail(id: .openrouter, days: days, range: otherRange, models: activity)
        #expect(stale.costPoints.map(\.part) == [.whole, .whole])
    }
}
