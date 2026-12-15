import Observation
import Foundation
import SwiftUI

/// @Observable @MainActor aggregation store — the single source of truth for the UI.
///
/// Orchestrates per-provider fetch fan-out via `withTaskGroup`, applies snapshots on MainActor,
/// persists the cache atomically after each successful refresh, and dispatches to
/// `ThresholdEngine` + `NotificationManager`.
///
/// **Plan 01.05 replaces the Phase 0 stub** (Plan 01.01) with the full implementation:
/// - `refresh(now:)` fans out via `withTaskGroup`, coalesces concurrent callers, applies 5s skip.
/// - `seedPlaceholder(providerID:displayName:status:)` pre-populates state for cold-launch UI (B10).
/// - `setRefreshInterval(_:)` stub — consumed by PollScheduler in Task 2 / Plan 01.08 composition.
///
/// **W4:** `ProviderState` is OWNED by `Domain/ProviderState.swift` (Plan 01.02).
/// This file IMPORTS it — no duplicate `Aggregation/ProviderState.swift`.
@Observable
@MainActor
public final class AggregateStore {

    // MARK: - Public observable state

    /// Per-provider UI state keyed by stable `ProviderID`.
    /// Seeded from cache on init (UI-07: no "Loading…" flash on relaunch).
    public private(set) var providers: [ProviderID: ProviderState] = [:]

    /// Rolled-up totals across all providers for today.
    public private(set) var totals: DailyTotals = .zero

    /// Timestamp of the last completed refresh tick. `nil` before the first poll.
    public private(set) var lastTick: Date?

    // MARK: - Dependencies

    private let registry: [any UsageProvider]
    /// Authoritative displayName per provider, derived from the registry at init.
    /// Used to overlay stale displayNames cached from older builds (e.g. lowercase
    /// "claude" before this provider was given the proper "Claude Code" name).
    private let displayNamesByID: [ProviderID: String]
    /// Plan 03-08 D-07: per-provider `capabilities.hasTokens` snapshot built
    /// from the registry at init. `rollupTotals()` excludes providers whose
    /// entry is `false` (quota-only, no token counts), so the
    /// cross-provider "Today total" never fabricates token figures from a
    /// provider that doesn't report them. Used by Plan 03-07's TotalsHeaderView
    /// to render the "Total excludes quota-only providers" footnote when
    /// `hasAnyQuotaOnlyProvider` is true.
    private let hasTokensByID: [ProviderID: Bool]
    private let hasCostByID: [ProviderID: Bool]
    private let clock: any Clock
    private let dayKeys: DayKeyOwner
    private let cache: any CacheStore
    /// Usage history writer (SPEC V15). Nil in tests that do not exercise history.
    private let history: HistoryStore?
    /// Plan 05-03: changed from `let` to `var` to allow live threshold rebuild (D-04).
    /// The class is `@MainActor` — mutating a stored property is safe.
    private var thresholds: ThresholdEngine
    private let notifications: any NotificationManager
    /// Plan 02.05 — per-(provider, day) FSM persistence + snooze (NOTIF-04 / NOTIF-05).
    /// Defaulted to `InMemoryNotificationStateStore()` so existing tests stay back-compat.
    private let notificationState: any NotificationStateStorage
    private let paceEngine: PaceEngine
    private let resetEngine: ResetEngine
    /// In-RAM last utilization per (provider, window) for recent-stream pace (B).
    private var paceSamples: [PaceSample] = []
    /// In-RAM last (utilization, resetsAt) per (provider, window) for reset-back detection.
    private var resetSamples: [ResetSample] = []
    /// Global pace-warning toggle. Default on; Settings / observePreferences flips it.
    private var paceWarningsEnabled: Bool = true
    /// Global reset-back notification toggle. Default on; Settings / observePreferences flips it.
    private var resetNotificationsEnabled: Bool = true
    /// Monthly spend caps, `config.toml` overlaid by Settings (V39).
    public private(set) var budgets: BudgetConfig = .none
    /// Providers whose last auth-relevant poll this run was `.ok` (V36). Empty at launch, so
    /// a provider failing auth on its first poll records no event.
    private var authenticated: Set<ProviderID> = []
    /// Providers with an auth lost event and no `.ok` since, so the next `.ok` records auth
    /// recovered (V36).
    private var authLost: Set<ProviderID> = []

    // MARK: - Coalescing state

    /// Tracks the in-flight refresh task so concurrent callers can await it rather than
    /// launching a second fan-out (POLL-03 coalesce).
    private var currentRefresh: Task<Void, Never>?

    // MARK: - Interval state (stub — consumed by PollScheduler / Plan 01.08)

    private var currentInterval: RefreshInterval = .m5

    // MARK: - Plan 02.06 — Per-provider circuit breakers (POLL-05)

    /// Lazy per-provider 5-strike circuit breakers (POLL-05) — separate from any
    /// provider-internal breaker (e.g. Claude's `/api/oauth/usage` 3-strike OAuth-usage
    /// breaker inside `ClaudeJSONLProvider`). Keyed by `ProviderID`; instantiated on
    /// first reference via `breaker(for:)`.
    private var perProviderBreakers: [ProviderID: CircuitBreaker] = [:]

    /// Providers hidden by Settings → Providers toggle (D-04).
    ///
    /// Kept separate from `providers` so a later `performRefresh` / cache rehydrate /
    /// `seedPlaceholder` cannot resurrect a user-disabled row. Absent = enabled.
    private var disabledProviderIDs: Set<ProviderID> = []

    // MARK: - Init

    /// Creates the store, immediately loading cached provider state so the UI shows
    /// prior data on first open without a "Loading…" flash (UI-07).
    public init(
        registry: [any UsageProvider],
        clock: any Clock,
        cache: any CacheStore,
        thresholds: ThresholdEngine,
        notifications: any NotificationManager,
        notificationState: any NotificationStateStorage = InMemoryNotificationStateStore(),
        dayKeys: DayKeyOwner = DayKeyOwner(),
        history: HistoryStore? = nil
    ) {
        self.registry = registry
        self.clock = clock
        self.dayKeys = dayKeys
        self.cache = cache
        self.history = history
        self.thresholds = thresholds
        self.notifications = notifications
        self.notificationState = notificationState
        self.paceEngine = PaceEngine(dayKeys: dayKeys)
        self.resetEngine = ResetEngine(dayKeys: dayKeys)

        var names: [ProviderID: String] = [:]
        // Plan 03-08 D-07: capture hasTokens alongside displayName in a single
        // pass over the registry. Both maps are keyed by ProviderID and used
        // by orthogonal subsystems (UI overlay + rollupTotals exclusion).
        var hasTokens: [ProviderID: Bool] = [:]
        var hasCost: [ProviderID: Bool] = [:]
        for p in registry {
            names[p.id] = p.displayName
            hasTokens[p.id] = p.capabilities.hasTokens
            hasCost[p.id] = p.capabilities.hasCost
        }
        self.displayNamesByID = names
        self.hasTokensByID = hasTokens
        self.hasCostByID = hasCost

        // UI-07: seed from cache synchronously before any view reads occur.
        // Drop cached rows for providers this build no longer ships.
        var loaded = cache.loadAll().filter { !ProviderID.retired.contains($0.key) }
        // Overlay registry-authoritative displayNames so renamed providers (e.g.
        // "claude" → "Claude Code") update on first launch after the rename
        // without requiring users to wipe their cache.
        for (id, authoritativeName) in names where loaded[id] != nil && loaded[id]?.displayName != authoritativeName {
            if let existing = loaded[id] {
                loaded[id] = ProviderState(
                    id: existing.id,
                    displayName: authoritativeName,
                    placeholderMessage: existing.placeholderMessage,
                    snapshot: existing.snapshot,
                    status: existing.status,
                    lastSuccess: existing.lastSuccess
                )
            }
        }
        self.providers = loaded
        rollupTotals()
    }

    // MARK: - Plan 02.05 — Snooze API (NOTIF-05 + default decision #2)

    /// Records "snoozed for today" for `providerID`, suppressing every threshold band on
    /// that provider until local-midnight rollover. Persists via `NotificationStateStorage`.
    public func snoozeToday(providerID: ProviderID, on now: Date) {
        let day = dayKeys.key(for: now)
        let existing = notificationState.record(forProviderID: providerID, day: day)
        let updated = NotificationStateRecord(
            lastBand: existing?.lastBand ?? .normal,
            snoozedUntilDay: day,
            firedPaceWindows: existing?.firedPaceWindows ?? [],
            firedResetKeys: existing?.firedResetKeys ?? []
        )
        notificationState.setRecord(updated, forProviderID: providerID, day: day)
    }

    /// Snoozes ALL currently-seeded providers for today. Used when the user taps Snooze
    /// on a coalesced notification — see `NotificationActionHandler`.
    public func snoozeAllToday(on now: Date) {
        for id in providers.keys {
            snoozeToday(providerID: id, on: now)
        }
    }

    // MARK: - Public API

    /// Fans out fetch to all registered providers concurrently via `withTaskGroup`.
    ///
    /// Coalescing rules (POLL-03):
    /// 1. If a refresh is already in flight, await it and return immediately.
    /// 2. If `now − lastTick < 5s`, skip entirely (debounce for popover-open triggers).
    public func refresh(now: Date) async {
        // Rule 1: coalesce — if a refresh is already running, wait for it
        if let existing = currentRefresh {
            await existing.value
            return
        }

        // Rule 2: 5-second skip
        if let last = lastTick, now.timeIntervalSince(last) < 5 {
            return
        }

        // Launch the refresh task and track it for coalescing.
        // Use an unowned capture instead of weak to get Task<Void, Never> (not Task<Void?, Never>).
        let task = Task { [unowned self] in
            await self.performRefresh(now: now)
        }
        currentRefresh = task
        await task.value
        currentRefresh = nil
    }

    /// Pre-populates a placeholder `ProviderState` so the UI shows a row immediately
    /// without waiting for the first poll (B10).
    ///
    /// Called by `AppDependencies.makeProduction()` (Plan 01.08) when no API key is configured,
    /// so the row shows "OpenRouter — not configured" instead of being absent.
    public func seedPlaceholder(
        providerID: ProviderID,
        displayName: String,
        placeholderMessage: String? = nil,
        status: ProviderStatus = .unauthenticated
    ) {
        // D-04: never surface a row the user explicitly disabled.
        guard !disabledProviderIDs.contains(providerID) else { return }
        providers[providerID] = ProviderState.placeholder(
            providerID: providerID,
            displayName: displayName,
            placeholderMessage: placeholderMessage,
            status: status
        )
        rollupTotals()
    }

    /// Stub for interval propagation — consumed by `PollScheduler` (Task 2) and
    /// wired in the composition root (Plan 01.08).
    public func setRefreshInterval(_ interval: RefreshInterval) {
        currentInterval = interval
    }

    // MARK: - Plan 05-03 — Hot-reload paths (D-04)

    /// The warning threshold quota bands and budgets fire at (V41).
    public var warningFraction: Double {
        thresholds.warningFraction
    }

    /// Replaces `ThresholdEngine` with a new instance using the updated warning fraction.
    ///
    /// Called by `AppDependencies.observePreferences` when `UserPreferencesStore.threshold`
    /// changes (D-04). The `UserDefaultsNotificationStateStore` (per-day FSM state) is NOT
    /// touched — existing records survive the swap intact (Research Q7 confirmed safe).
    public func updateWarningFraction(_ newFraction: Double) {
        thresholds = ThresholdEngine(warningFraction: newFraction, dayKeys: dayKeys)
    }

    /// Enables or disables pace-limit warnings for every provider.
    public func updatePaceWarningsEnabled(_ enabled: Bool) {
        paceWarningsEnabled = enabled
    }

    /// Enables or disables reset-back notifications for every provider.
    public func updateResetNotificationsEnabled(_ enabled: Bool) {
        resetNotificationsEnabled = enabled
    }

    /// Replaces the monthly budgets; the next poll checks month spend against them (V41).
    public func updateBudgets(_ budgets: BudgetConfig) {
        self.budgets = budgets
    }

    /// Enables or disables a provider at runtime per D-04 (CONTEXT.md).
    ///
    /// - When disabled: records the id in `disabledProviderIDs` (so `performRefresh` and
    ///   `apply` skip it) and removes the row so the popover hides it.
    /// - When enabled: re-includes the provider on the next scheduler tick.
    ///   No immediate re-fetch is triggered (Pitfall 5 — no fetch storm).
    ///
    /// Called by `AppDependencies.observePreferences` when `preferences.providerEnabled`
    /// changes. SettingsProvidersTab only mutates the UserDefaults flag via
    /// `preferences.setProviderEnabled(_:enabled:)` — the AggregateStore wiring lives here.
    public func setProviderEnabled(_ providerID: ProviderID, enabled: Bool) {
        if !enabled {
            // Remember the disable so later refresh/apply/seed cannot resurrect the row.
            // Also drop it from the visible dictionary immediately (D-04: "store hides row").
            disabledProviderIDs.insert(providerID)
            providers.removeValue(forKey: providerID)
            rollupTotals()
        } else {
            disabledProviderIDs.remove(providerID)
            // Re-include: seed a placeholder so the row appears on the next tick.
            // The poll scheduler will pick it up on its next interval — no immediate fetch.
            if providers[providerID] == nil {
                let displayName = displayNamesByID[providerID] ?? providerID.displayHint
                providers[providerID] = ProviderState.placeholder(
                    providerID: providerID,
                    displayName: displayName,
                    status: .unauthenticated
                )
                rollupTotals()
            }
        }
    }

    // MARK: - Plan 02.07 — Stale-data + max quota fraction + menu bar tint (UI-08 / UI-09)

    /// UI-08: returns `true` when the provider's last successful fetch is older than
    /// `2 × currentInterval`, signalling that the data on screen is stale and the row's
    /// `StatusDot` + `RelativeTimestampLabel` should render dimmed.
    ///
    /// Returns `false` when:
    /// - the provider has never produced a `lastSuccess` (no stale baseline yet), OR
    /// - the current refresh interval is `.manual` (`seconds == nil`) — manual refresh has
    ///   no expected cadence and so no automatic "stale" inference is meaningful.
    public func isStale(_ providerID: ProviderID, now: Date) -> Bool {
        guard let state = providers[providerID], let last = state.lastSuccess else {
            return false
        }
        // `.manual` interval = never auto-stale (no expected refresh cadence).
        guard let intervalSec = currentInterval.seconds else {
            return false
        }
        return now.timeIntervalSince(last) > 2.0 * intervalSec
    }

    /// UI-09: the highest quota utilization across all currently-known providers.
    ///
    /// For each provider the contribution is `max(primary quota fraction OR snapshot.quotaWindows
    /// max utilization)`. The cross-provider max of those per-provider values is returned. Returns
    /// `0` when no providers report quota data — semantically "all clear".
    ///
    /// Used by the menu bar icon tint (`menuBarTint`) so the user sees the worst-case quota
    /// across every provider at a glance without opening the popover.
    public var maxQuotaFraction: Double {
        let perProvider: [Double] = providers.values.compactMap { state -> Double? in
            guard let snap = state.snapshot else { return nil }
            let primary = snap.quota?.fraction
            let windowMax = snap.quotaWindows?.compactMap(\.utilization).max()
            let candidates = [primary, windowMax].compactMap { $0 }
            return candidates.max()
        }
        return perProvider.max() ?? 0
    }

    /// UI-09 / Pitfall 9: SwiftUI `Color` for the menu bar icon's `.foregroundStyle(...)`.
    ///
    /// Bands (matches REQUIREMENTS UI-09 / ThresholdState breakpoints):
    /// - `>= 0.95` → `.red`     (critical / exceeded)
    /// - `>= 0.80` → `.yellow`  (warning)
    /// - otherwise → `.green`   (healthy; includes 0 = no quota data)
    ///
    /// Note: SwiftUI `Color` is imported at the file top. `AggregateStore` is already an
    /// `@Observable` view-model concern, so importing SwiftUI is appropriate; the alternative
    /// (exposing a `ThresholdBand` and computing `Color` in the App layer) trades a marginal
    /// architectural purity for an additional indirection in every label binding. Snap
    /// transitions (no animation) are acceptable per Pitfall 9.
    public var menuBarTint: Color {
        let f = maxQuotaFraction
        if f >= 0.95 { return .red }
        if f >= 0.80 { return .yellow }
        return .green
    }

    // MARK: - Private refresh logic

    private func performRefresh(now: Date) async {
        // Plan 02.06 — Pre-compute per-provider gating BEFORE fan-out:
        // 0. D-04: skip user-disabled providers entirely (no fetch, no row revive).
        // 1. POLL-05: skip providers whose 5-strike breaker is currently open.
        // Registered providers are always fetched, whatever their current status:
        // `.unauthenticated` in the store is a placeholder or a provider's "no data
        // source" sentinel, never a terminal verdict (a rejected key is `.error(.auth)`).
        var gateDecisions: [(provider: any UsageProvider, allow: Bool, openBreaker: Bool)] = []
        for p in registry {
            // D-04 — user disabled in Settings; leave no task and keep row hidden.
            if disabledProviderIDs.contains(p.id) {
                continue
            }
            let cb = breaker(for: p.id)
            let allow = await cb.canAttempt(now: now)
            gateDecisions.append((p, allow, !allow))
        }
        // Each provider's last sample before this poll, for band carry-over (V35).
        let previousSnapshots = providers.compactMapValues(\.snapshot)
        var polled: [ProviderID] = []

        await withTaskGroup(of: (ProviderID, Result<UsageSnapshot, Error>).self) { group in
            for decision in gateDecisions {
                let p = decision.provider
                if !decision.allow {
                    if decision.openBreaker {
                        // POLL-05: breaker is open — surface as error result so apply(_:for:)
                        // marks the provider state appropriately.
                        let openErr = ProviderError(kind: .http, message: "circuit-open")
                        group.addTask { (p.id, .failure(openErr)) }
                    }
                    continue
                }
                group.addTask {
                    do {
                        return (p.id, .success(try await p.fetch(now: now)))
                    } catch {
                        return (p.id, .failure(error))
                    }
                }
            }

            for await (id, result) in group {
                switch result {
                case .success:
                    await breaker(for: id).recordSuccess()
                case .failure(let err):
                    let pe = ProviderError.from(err)
                    if pe.kind == .auth || pe.kind == .paymentRequired {
                        // POLL-06: 4xx (non-429) — do NOT increment the breaker
                        // (config-change required, not endpoint flakiness).
                    } else if pe.message == "circuit-open" {
                        // Already-open breaker — don't double-count.
                    } else {
                        await breaker(for: id).recordFailure(now: now)
                    }
                }
                apply(result, for: id, now: now)
                polled.append(id)
            }
        }

        lastTick = now
        var events = authEvents(for: polled, now: now)
        events += await fireThresholdNotificationsIfNeeded(now: now, previousSnapshots: previousSnapshots)
        events += await firePaceNotificationsIfNeeded(now: now)
        events += await fireResetNotificationsIfNeeded(now: now)
        cache.save(providers)
        await recordHistory(now: now, events: events)
    }

    /// Folds the providers that were `.ok` on this poll into the open history day (V11, V15),
    /// with this poll's usage events on the same write (V38). A stale snapshot kept after an
    /// error is not a sample. Budget crossings are notified one budget per notification, with
    /// no snooze gate (V41, V66).
    private func recordHistory(now: Date, events: [UsageEvent]) async {
        guard let history else { return }
        let samples = providers.values
            .filter { $0.status == .ok(lastSuccess: now) }
            .compactMap(\.snapshot)
        let crossings = await history.record(
            samples, events: events, budgets: budgets, warningFraction: thresholds.warningFraction, at: now)
        let decisions = BudgetEngine.decisions(
            for: crossings,
            month: String(dayKeys.key(for: now).prefix(7)),
            displayName: { [displayNamesByID] id in displayNamesByID[id] ?? id.displayHint }
        )
        for decision in decisions {
            await notifications.schedule([decision])
        }
    }

    /// Auth lost when a polled provider goes from authenticated to a rejected or missing
    /// credential, auth recovered on its first `.ok` after that (V36). Statuses that say
    /// nothing about auth (network errors, breaker trips, not running) leave the state as
    /// it is, and a degraded `.ok` is skipped (V37). Auth events are never notified.
    private func authEvents(for polled: [ProviderID], now: Date) -> [UsageEvent] {
        var events: [UsageEvent] = []
        for id in polled {
            guard let state = providers[id], let isAuthenticated = Self.isAuthenticated(state.status)
            else { continue }
            let kind: UsageEventKind
            if isAuthenticated {
                if state.snapshot?.raw["note"] == ThresholdEngine.degradedTag { continue }
                authenticated.insert(id)
                guard authLost.remove(id) != nil else { continue }
                kind = .authRecovered
            } else {
                guard authenticated.remove(id) != nil else { continue }
                authLost.insert(id)
                kind = .authLost
            }
            events.append(UsageEvent(time: now, provider: id, kind: kind, fraction: 0, notified: false))
        }
        return events
    }

    /// True for `.ok`, false for a rejected key, payment required, or no credential (V36),
    /// nil for a status that says nothing about auth.
    private static func isAuthenticated(_ status: ProviderStatus) -> Bool? {
        switch status {
        case .ok:
            return true
        case .unauthenticated:
            return false
        case .stale(_, let error), .error(let error):
            return error.kind == .auth || error.kind == .paymentRequired ? false : nil
        case .notRunning, .disabled:
            return nil
        }
    }

    /// The usage event for one engine crossing at `now` (V33, V34).
    private func usageEvent(_ crossing: QuotaCrossing, at now: Date, carriedOver: Bool = false) -> UsageEvent {
        UsageEvent(
            time: now,
            provider: crossing.providerID,
            kind: crossing.kind,
            window: crossing.window,
            fraction: crossing.fraction,
            notified: crossing.notified,
            carriedOver: carriedOver
        )
    }

    /// A band crossing is carried over when the provider's last sample before this poll is
    /// from an earlier day and already in that band: band state starts fresh each day key,
    /// so the crossing did not happen today (V35).
    private func isCarriedOver(_ crossing: QuotaCrossing, previous: UsageSnapshot?, day: String) -> Bool {
        guard let band = ThresholdBand(eventKind: crossing.kind),
              let previous,
              previous.raw["note"] != ThresholdEngine.degradedTag,
              let fraction = previous.quota?.fraction,
              dayKeys.wallKey(for: previous.asOf) < day
        else { return false }
        return thresholds.currentBand(for: fraction) >= band
    }

    /// Lazily creates (or returns the existing) per-provider 5-strike POLL-05 circuit breaker.
    ///
    /// Default thresholds: `threshold = 5`, `cooldown = 300s` — matches RESEARCH §F.2.
    /// The provider-internal Claude OAuth-usage breaker (3-strike, Pitfall 5) is SEPARATE
    /// from this one and lives inside `ClaudeJSONLProvider`.
    private func breaker(for id: ProviderID) -> CircuitBreaker {
        if let existing = perProviderBreakers[id] {
            return existing
        }
        let b = CircuitBreaker()
        perProviderBreakers[id] = b
        return b
    }

    /// Applies a per-provider fetch result, updating the provider's `ProviderState`.
    private func apply(_ result: Result<UsageSnapshot, Error>, for id: ProviderID, now: Date) {
        // D-04: a fetch that crossed the disable edge must not recreate the hidden row.
        guard !disabledProviderIDs.contains(id) else { return }
        let authoritativeName = displayNamesByID[id] ?? id.rawValue
        switch result {
        case .success(let snap):
            if let existing = providers[id] {
                providers[id] = existing.applying(snapshot: snap, at: now)
            } else {
                let seed = ProviderState.initial(snapshot: snap, at: now)
                providers[id] = ProviderState(
                    id: seed.id,
                    displayName: authoritativeName,
                    placeholderMessage: seed.placeholderMessage,
                    snapshot: seed.snapshot,
                    status: seed.status,
                    lastSuccess: seed.lastSuccess
                )
            }
        case .failure(let error):
            if let existing = providers[id] {
                providers[id] = existing.applyingError(error, at: now)
            } else {
                let seed = ProviderState.initialError(error, at: now)
                providers[id] = ProviderState(
                    id: id,
                    displayName: authoritativeName,
                    placeholderMessage: seed.placeholderMessage,
                    snapshot: seed.snapshot,
                    status: seed.status,
                    lastSuccess: seed.lastSuccess
                )
            }
        }
        // The header must move with the rows: results land one provider at a time and
        // the slowest fetch (agy /usage) can take over 10 s.
        rollupTotals()
    }

    /// Sums `costTodayUSD` and `tokensToday` across all provider snapshots,
    /// excluding providers whose `ProviderCapabilities.hasTokens == false`
    /// (Plan 03-08 D-07 — quota-only providers contribute 0
    /// tokens AND 0 USD to the cross-provider total). `nil` tokens within a
    /// snapshot are treated as 0 (OpenRouter does not report token counts).
    ///
    /// The exclusion uses the init-time `hasTokensByID` snapshot rather than
    /// re-reading `UsageProvider.capabilities` (which would require an actor
    /// hop). Providers not present in `hasTokensByID` (cache-restored
    /// placeholders without a registered actor) are included by default —
    /// they'd contribute 0 anyway since their snapshot.tokensToday is nil.
    private func rollupTotals() {
        var totalTokens = 0
        var totalCost: Decimal = 0
        for (id, state) in providers {
            guard let snap = state.snapshot else { continue }
            // D-07: quota-only providers contribute no tokens. Cost still
            // counts when the snapshot has it (Grok management USD, V70).
            if hasTokensByID[id] != false {
                totalTokens += snap.tokensToday ?? 0
            }
            if hasCostByID[id] != false, let cost = snap.costTodayUSD {
                totalCost += cost
            }
        }
        totals = DailyTotals(tokens: totalTokens, costUSD: totalCost)
    }

    /// Plan 03-08 / Plan 03-07: `true` when at least one registered provider
    /// reports `capabilities.hasTokens == false` (i.e. it contributes nothing
    /// to the cross-provider "Today total" per D-07). Plan 03-07's
    /// `TotalsHeaderView` reads this to decide whether to render the
    /// "Total excludes quota-only providers" footnote.
    public var hasAnyQuotaOnlyProvider: Bool {
        hasTokensByID.values.contains(false)
    }

    /// Calls the FSM-aware `ThresholdEngine.evaluate(for:now:snoozedUntilDay:lastBands:)`
    /// (Plan 02.05) and dispatches the notified decisions to `NotificationManager`. Advances
    /// `lastBand` for every crossing, snoozed or not (SPEC V34). Returns the crossings as
    /// usage events.
    private func fireThresholdNotificationsIfNeeded(
        now: Date,
        previousSnapshots: [ProviderID: UsageSnapshot]
    ) async -> [UsageEvent] {
        let snapshots = providers.values.compactMap(\.snapshot)
        let day = dayKeys.key(for: now)
        let allRecords = notificationState.allRecordsForToday(day)
        let lastBands: [ProviderID: ThresholdBand] = Dictionary(
            uniqueKeysWithValues: allRecords.map { ($0.0, $0.1.lastBand) }
        )
        let snoozedUntilDay: [ProviderID: String] = Dictionary(
            uniqueKeysWithValues: allRecords.compactMap { pid, rec in
                rec.snoozedUntilDay.map { (pid, $0) }
            }
        )

        let result = thresholds.evaluate(
            for: snapshots,
            now: now,
            snoozedUntilDay: snoozedUntilDay,
            lastBands: lastBands
        )
        await notifications.schedule(result.decisions)
        advanceNotificationState(for: result.crossings, day: day)
        return result.crossings.map { crossing in
            usageEvent(
                crossing,
                at: now,
                carriedOver: isCarriedOver(crossing, previous: previousSnapshots[crossing.providerID], day: day)
            )
        }
    }

    /// Records every crossing in today's notification state, notified or not (SPEC V34):
    /// bands raise `lastBand`, pace and reset add their `stateKey` to the fired sets.
    /// Snooze state is preserved.
    private func advanceNotificationState(for crossings: [QuotaCrossing], day: String) {
        for crossing in crossings {
            let existing = notificationState.record(forProviderID: crossing.providerID, day: day)
            var lastBand = existing?.lastBand ?? .normal
            var firedPace = existing?.firedPaceWindows ?? []
            var firedResets = existing?.firedResetKeys ?? []
            switch crossing.kind {
            case .pace:
                if let key = crossing.stateKey, !firedPace.contains(key) { firedPace.append(key) }
            case .reset:
                if let key = crossing.stateKey, !firedResets.contains(key) { firedResets.append(key) }
            default:
                if let band = ThresholdBand(eventKind: crossing.kind) { lastBand = max(lastBand, band) }
            }
            notificationState.setRecord(
                NotificationStateRecord(
                    lastBand: lastBand,
                    snoozedUntilDay: existing?.snoozedUntilDay,
                    firedPaceWindows: firedPace,
                    firedResetKeys: firedResets
                ),
                forProviderID: crossing.providerID,
                day: day
            )
        }
    }

    /// Evaluates window-average + recent-stream pace independently of the 80/95/100% FSM.
    /// Each pace decision is scheduled alone so it is not coalesced into "N providers crossed 80%".
    /// Returns the crossings as usage events.
    private func firePaceNotificationsIfNeeded(now: Date) async -> [UsageEvent] {
        let snapshots = providers.values.compactMap(\.snapshot)
        let day = dayKeys.key(for: now)
        let allRecords = notificationState.allRecordsForToday(day)
        let snoozedUntilDay: [ProviderID: String] = Dictionary(
            uniqueKeysWithValues: allRecords.compactMap { pid, rec in
                rec.snoozedUntilDay.map { (pid, $0) }
            }
        )
        let alreadyFired: [ProviderID: Set<String>] = Dictionary(
            uniqueKeysWithValues: allRecords.map { pid, rec in
                (pid, Set(rec.firedPaceWindows))
            }
        )

        let result = paceEngine.decisions(
            for: snapshots,
            now: now,
            previous: paceSamples,
            snoozedUntilDay: snoozedUntilDay,
            alreadyFired: alreadyFired,
            enabled: paceWarningsEnabled
        )
        paceSamples = result.nextSamples

        for decision in result.decisions {
            await notifications.schedule([decision])
        }
        advanceNotificationState(for: result.crossings, day: day)
        return result.crossings.map { usageEvent($0, at: now) }
    }

    /// Evaluates quota-window resets independently of the 80/95/100% FSM and pace warnings.
    /// Each reset decision is scheduled alone so it is not coalesced into "N providers crossed 80%".
    /// Snooze-today does not suppress these — snooze is for "running out", not "you're back".
    /// Returns the crossings as usage events.
    private func fireResetNotificationsIfNeeded(now: Date) async -> [UsageEvent] {
        let snapshots = providers.values.compactMap(\.snapshot)
        let day = dayKeys.key(for: now)
        let allRecords = notificationState.allRecordsForToday(day)
        let alreadyFired: [ProviderID: Set<String>] = Dictionary(
            uniqueKeysWithValues: allRecords.map { pid, rec in
                (pid, Set(rec.firedResetKeys))
            }
        )

        let result = resetEngine.decisions(
            for: snapshots,
            now: now,
            previous: resetSamples,
            alreadyFired: alreadyFired,
            warningFraction: thresholds.warningFraction,
            enabled: resetNotificationsEnabled
        )
        resetSamples = result.nextSamples

        for decision in result.decisions {
            await notifications.schedule([decision])
        }
        advanceNotificationState(for: result.crossings, day: day)
        return result.crossings.map { usageEvent($0, at: now) }
    }
}
