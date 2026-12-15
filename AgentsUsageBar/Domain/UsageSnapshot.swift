import Foundation

/// An immutable snapshot of one provider's usage data as of a single poll cycle.
///
/// Produced by a provider's `fetch(now:)` and stored in `ProviderState.snapshot`.
/// `ProviderRowView` reads fields directly — nil means "not available for this provider".
public struct UsageSnapshot: Sendable, Equatable, Codable {

    /// The provider this snapshot belongs to.
    public let providerID: ProviderID

    /// Timestamp of the poll that produced this snapshot.
    public let asOf: Date

    /// Tokens consumed today, if the provider exposes a token count.
    ///
    /// OpenRouter exposes no per-request token field in `/api/v1/credits` or `/api/v1/key` —
    /// Phase 1 always sets this to `nil`. Future providers (Claude, Codex) will populate it.
    public let tokensToday: Int?

    /// USD cost accumulated today using the baseline-delta approach (D-01).
    /// `nil` on cold launch before the second poll completes (D-03).
    public let costTodayUSD: Decimal?

    /// Account balance: `total_credits − total_usage` (RESEARCH.md Open Question 3, ROUTER-03).
    /// `nil` for providers that do not expose balance.
    public let balanceUSD: Decimal?

    /// Credit quota, if the provider enforces one.
    /// `nil` for no-limit accounts (D-14, ROUTER-03); threshold engine skips these.
    public let quota: Quota?

    /// Raw provider-specific fields for debugging.
    /// Phase 1 always ships `[:]`; Phase 5 Settings exposes this for developer inspection.
    public let raw: [String: String]

    /// Time-bounded quota windows from the Anthropic OAuth usage endpoint (CLAUDE-04).
    ///
    /// Populated by `ClaudeOAuthClient.getUsage()` in Plan 02.04. All Phase 1 providers
    /// (OpenRouter) and existing tests omit this parameter — default `nil` preserves
    /// backwards-compat.
    ///
    /// Open Question 4 (RESEARCH): Only Claude Max/Pro accounts expose quota windows;
    /// pay-per-token accounts return an empty or absent `quota_windows` array.
    public let quotaWindows: [QuotaWindow]?

    /// Per-account usage split for providers that aggregate several accounts into one
    /// row (Claude hook mode across ccs instances). `nil` for every other provider and
    /// for single-account feeds; `ProviderRowView` renders one indented child row per
    /// element when ≥2 are present.
    ///
    /// Decoding compatibility: `Optional` + synthesised `init(from:)`, so cache envelopes
    /// written before this field existed decode with `accounts == nil` (same pattern as
    /// `tooltipLabel`).
    public var accounts: [AccountUsage]?

    /// Provider-reported spend per calendar period (OpenRouter `usage_daily`,
    /// `usage_weekly`, `usage_monthly`). Periods are the provider's own — UTC
    /// for OpenRouter — not local midnight, so never mix into today's total.
    public let periodSpendUSD: PeriodSpend?

    public struct PeriodSpend: Sendable, Equatable, Codable {
        public let day: Decimal
        public let week: Decimal
        public let month: Decimal

        public init(day: Decimal, week: Decimal, month: Decimal) {
            self.day = day
            self.week = week
            self.month = month
        }
    }

    /// One account's slice of an aggregated provider row.
    public struct AccountUsage: Sendable, Equatable, Codable, Identifiable {
        /// Account key — "default" for `~/.claude`, else the ccs instance slug.
        public let name: String
        /// Today's cost reported by this account's sessions. `nil` = no data today.
        public let costTodayUSD: Decimal?
        /// Today's tokens from this account's sessions (V9). `nil` = not attributed.
        public var tokensToday: Int?
        /// Max utilization across this account's 5h/7d windows (notifications).
        /// The child glance bar uses `displayedQuota` (5h when present).
        public let quota: Quota?
        /// This account's own quota windows (plain "5h"/"7d" names, with `resetsAt`).
        public let quotaWindows: [QuotaWindow]?
        /// Billing and identity at poll time, for history. Not cached in `today.json`.
        public var accountInfo: AccountInfo?

        public var id: String { name }

        private enum CodingKeys: String, CodingKey {
            case name, costTodayUSD, tokensToday, quota, quotaWindows
        }

        public init(
            name: String,
            costTodayUSD: Decimal?,
            quota: Quota?,
            quotaWindows: [QuotaWindow]?,
            tokensToday: Int? = nil,
            accountInfo: AccountInfo? = nil
        ) {
            self.name = name
            self.costTodayUSD = costTodayUSD
            self.tokensToday = tokensToday
            self.quota = quota
            self.quotaWindows = quotaWindows
            self.accountInfo = accountInfo
        }

        /// Glance-bar quota: the 5-hour session window when this account has one.
        ///
        /// `quota` stays `max(5h, 7d)` so notifications still fire on a high weekly
        /// window. Pairing that max with a 5h reset caption painted weekly 68% as
        /// if it were the current session (live 2026-09-09: work 5h 24%, 7d 68%).
        public var displayedQuota: Quota? {
            if let five = quotaWindows?.first(where: \.isFiveHour), let q = five.asQuota {
                return q
            }
            return quota
        }

        /// Reset shown next to the glance bar — the 5h window when present, else soonest.
        public var displayedResetsAt: Date? {
            if let five = quotaWindows?.first(where: \.isFiveHour) {
                return five.resetsAt
            }
            return quotaWindows?.compactMap(\.resetsAt).min()
        }
    }

    /// Optional tooltip surfaced via SwiftUI `.help()` on `ProviderRowView` (D-15).
    ///
    /// Carries Codex `plan_type` (e.g. `"plus"`, `"pro"`, `"team"`, `"enterprise"`)
    /// so the provider-name label can disclose
    /// account-tier context on cursor hover without claiming a dedicated UI
    /// row. `nil` for providers that don't surface a tier (OpenRouter, Claude
    /// today, all Phase 1/2 call sites by default).
    ///
    /// Decoding compatibility: the field is `Decodable` via synthesised
    /// `init(from:)` and is `Optional`, so existing on-disk cache envelopes
    /// written before this field existed continue to decode without error
    /// (the synthesised decoder reads absent optional keys as `nil`).
    public let tooltipLabel: String?

    /// Billing and identity of a provider shown without `accounts`, for history (SPEC V9,
    /// V25). Nil uses the provider's fixed billing model. Not cached in `today.json`.
    public var accountInfo: AccountInfo?

    /// True when `costTodayUSD` is tokens times the bundled price table (SPEC V10, I8).
    /// Not cached in `today.json`.
    public var costEstimated = false

    private enum CodingKeys: String, CodingKey {
        case providerID, asOf, tokensToday, costTodayUSD, balanceUSD, quota, raw, quotaWindows
        case accounts, periodSpendUSD, tooltipLabel
    }

    public init(
        providerID: ProviderID,
        asOf: Date,
        tokensToday: Int?,
        costTodayUSD: Decimal?,
        balanceUSD: Decimal?,
        quota: Quota?,
        raw: [String: String],
        quotaWindows: [QuotaWindow]? = nil,
        tooltipLabel: String? = nil,
        accounts: [AccountUsage]? = nil,
        periodSpendUSD: PeriodSpend? = nil
    ) {
        self.providerID = providerID
        self.asOf = asOf
        self.tokensToday = tokensToday
        self.costTodayUSD = costTodayUSD
        self.balanceUSD = balanceUSD
        self.quota = quota
        self.raw = raw
        self.quotaWindows = quotaWindows
        self.tooltipLabel = tooltipLabel
        self.accounts = accounts
        self.periodSpendUSD = periodSpendUSD
    }

    /// Glance-bar quota. Claude prefers its 5-hour session window. Every other provider
    /// shows stored `quota` (the most-used window), the same figure as its caption and
    /// `aub`: Antigravity's "Gemini Models 5h" once drew 53% under a "99% used" caption.
    /// Notifications keep using `quota`.
    public var displayedQuota: Quota? {
        if let accounts, !accounts.isEmpty {
            guard let used = accounts.compactMap({ $0.displayedQuota?.used }).max() else {
                return quota
            }
            return Quota(used: used, limit: 1.0, remaining: max(0, 1.0 - used))
        }
        let fiveHour = providerID == .claude
            ? quotaWindows?.filter(\.isFiveHour).compactMap(\.utilization) ?? []
            : []
        if let used = fiveHour.max() {
            return Quota(used: used, limit: 1.0, remaining: max(0, 1.0 - used))
        }
        return quota
    }

    /// Reset next to the glance bar: the window the bar draws, else the soonest reset.
    public var displayedResetsAt: Date? {
        let windows = quotaWindows ?? []
        if let used = displayedQuota?.used, let shown = windows.first(where: { $0.utilization == used }) {
            return shown.resetsAt
        }
        return windows.compactMap(\.resetsAt).min()
    }

    /// Secondary-line caption when a provider has quota but no today tokens/cost
    /// (Grok billing, Antigravity windows). `nil` keeps the existing "— · —" dashes.
    public var quotaUsageCaption: String? {
        guard tokensToday == nil, costTodayUSD == nil, let quota else { return nil }
        let pct = Int((quota.fraction * 100).rounded())
        if let period = raw["period"], !period.isEmpty {
            return "\(pct)% used · \(period)"
        }
        return "\(pct)% used"
    }
}


/// How one account pays and who it is, captured at poll time for usage history
/// (SPEC V9, V21, V25, I6). Lives in memory only.
public struct AccountInfo: Sendable, Equatable {
    public var billingModel: BillingModel
    public var plan: String?
    /// The provider's own account id (Codex `account_id`). History stores only its salted
    /// hash (V21).
    public var accountID: String?

    public init(billingModel: BillingModel, plan: String? = nil, accountID: String? = nil) {
        self.billingModel = billingModel
        self.plan = plan
        self.accountID = accountID
    }
}
