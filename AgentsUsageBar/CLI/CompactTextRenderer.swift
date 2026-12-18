import Foundation
import Darwin

enum MeterPalette {
    static func paint(_ text: String, code: Int, color: Bool) -> String {
        guard color, text.contains(where: { !$0.isWhitespace }) else { return text }
        return "\u{001B}[38;5;\(code)m\(text)\(CLIFormat.ansiReset)"
    }

    static func gradient(_ text: String, width: Int? = nil, color: Bool) -> String {
        guard color else { return text }
        let palette = [87, 81, 75, 105, 141, 177, 212, 211]
        let cells = Array(text)
        let span = width ?? cells.count
        var result = ""
        var start = 0
        while start < cells.count {
            let band = start * palette.count / span
            let end = min(cells.count, ((band + 1) * span + palette.count - 1) / palette.count)
            result += paint(String(cells[start..<end]), code: palette[band], color: true)
            start = end
        }
        return result
    }
}

public enum CompactTextRenderer {

    /// Base column widths; the output width these produce is used when no
    /// terminal width is known (pipes, tests).
    public static let baseNameWidth = 12
    public static let baseBarWidth = 10
    static let minBarWidth = 5
    static let maxBarWidth = 20
    static let minNameWidth = 4

    /// Terminal width: `TIOCGWINSZ` on a TTY, else `$COLUMNS`, else `nil`.
    public static func terminalWidth(
        isTTY: Bool = isatty(STDOUT_FILENO) != 0,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Int? {
        if isTTY {
            var size = winsize()
            if ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0 {
                return Int(size.ws_col)
            }
        }
        if let cols = environment["COLUMNS"].flatMap(Int.init), cols > 0 {
            return cols
        }
        return nil
    }

    /// - Parameters:
    ///   - width: available columns; `nil` renders at the base width.
    ///   - timeZone: zone for the header clock (tests pin UTC).
    ///   - providerOrder: stored `provider-order` ids; empty = `allKnown` order.
    public static func render(
        _ report: UsageReport,
        view: CLIView,
        color: Bool,
        width: Int?,
        timeZone: TimeZone = .current,
        providerOrder: [ProviderID] = [],
        style: CLITheme = .compact
    ) -> String {
        let providers = ProviderID.ordered(
            report.providers.filter { $0.status != .disabled }, id: \.id, preference: providerOrder
        )
        let remote = providers.filter { !$0.isLocal }
        let now = report.asOf

        var lines: [Line] = []
        for p in remote {
            lines.append(contentsOf: view == .usage ? usageLines(p, now: now) : quotaLines(p, now: now))
        }
        let local = view == .usage ? localItems(providers.filter(\.isLocal)) : []

        let layout = Layout.fit(lines, width: width)
        let totals = view == .usage ? headerTotals(report, timeZone: timeZone) : nil
        var out = header(
            totals: totals, summary: severityLine(lines), style: style, color: color,
            width: width, layout: layout
        )
        if providers.isEmpty {
            let message = report.source == .cached
                ? "no cached data yet — run aub --live"
                : "no providers enabled"
            out.append(dim(message, color: color))
        }
        out.append(contentsOf: lines.map { layout.render($0, color: color, style: style) })
        if !local.isEmpty {
            out.append(contentsOf: localLines(local, width: width ?? layout.totalWidth))
        }
        return out.joined(separator: "\n") + "\n"
    }

    private static func header(
        totals: String?, summary: String, style: CLITheme, color: Bool, width: Int?, layout: Layout
    ) -> [String] {
        func ink(_ code: Int, _ text: String) -> String {
            MeterPalette.paint(text, code: code, color: color)
        }
        func fits(_ indent: Int) -> Bool {
            max(totals?.count ?? 0, summary.count) + indent <= (width ?? .max)
        }
        var lines = [totals, summary].compactMap { $0 }
        let mode = totals == nil ? "QUOTA" : "USAGE"
        let title = totals ?? "Quota windows"
        let length = min(layout.totalWidth, width ?? layout.totalWidth)
        switch style {
        case .compact, .classic: break
        case .prism:
            if fits(11) {
                let logo = MeterPalette.gradient("▁▂▃▅▇▅▃▂▁", color: color)
                lines = [logo + "  " + ink(87, totals ?? mode), "           " + summary]
            }
            lines.append(MeterPalette.gradient(String(repeating: "─", count: length), color: color))
        case .arcade:
            if fits(10) {
                lines = [
                    ink(121, " ▄▄███▄▄ ") + " " + ink(221, "AUB  /  " + mode),
                    ink(121, "█ ▀   ▀ █") + " " + title,
                    ink(121, " ▀▀███▀▀ ") + " " + summary,
                ]
            }
            lines.append(ink(221, String((0..<length).map { $0.isMultiple(of: 2) ? "▀" : "▄" })))
        case .lunar:
            if fits(31) {
                lines = [
                    ink(189, "    ·    ✦        ") + ink(221, "▄██▄") + ink(189, "    ˚  ") + ink(141, "  A U B   /   " + mode),
                    ink(105, "      ▂▅▇▅▂    ") + ink(141, "▁▃▅") + ink(221, "▀██▀") + ink(141, "  ▂▄▂  ") + "  " + ink(189, title),
                    ink(105, "▁▂▄▆████████▆▄▃") + ink(141, "▅███▇▅▄▅▇███▅▂") + "  " + summary,
                ]
            }
            lines.append(ink(141, String(repeating: "─", count: length)))
        case .deck:
            if fits(20) {
                lines = [
                    ink(180, "╭───────────────╮") + "   " + ink(221, "▶ PLAY    AUB  /  " + mode),
                    ink(180, "│ ") + ink(221, "(✳)═══════(✳)") + ink(180, " │") + "   " + title,
                    ink(180, "╰───┴───────┴───╯") + "   " + summary,
                ]
            }
            let scale = fits(20) && layout.barWidth >= 10 ? layout.deckScale : String(repeating: "─", count: length)
            lines.append(ink(243, scale))
        case .bonsai:
            if fits(21) {
                lines = [
                    ink(113, "      ▂▄") + ink(218, "✿") + ink(113, "▄▂   ▂▄▂  ") + "  " + ink(218, "A U B   /   " + mode),
                    ink(113, "   ▄█") + ink(218, "✿") + ink(113, "███") + ink(180, "╲")
                        + ink(113, "▅██") + ink(218, "✿") + ink(113, "██▀  ") + "  " + title,
                    ink(113, "  ▀▀▀▀") + ink(180, "╲━━━╋━━╯     ") + "  " + summary,
                ]
            }
            if fits(21), length >= 24 {
                lines.append(ink(180, "     ▄▄▄▄╱▄▄▄▄     ") + ink(113, "  ──❧" + String(repeating: "─", count: length - 24)))
            } else {
                lines.append(ink(113, String(repeating: "─", count: length)))
            }
        }
        return lines
    }

    // MARK: - Line model

    enum Severity: Equatable, Sendable {
        case normal, warning, critical

        /// Banded on the displayed whole percent so glyph, colour and number agree (V9).
        init(_ fraction: Double?) {
            guard let f = fraction else { self = .normal; return }
            let pct = Int((f * 100).rounded())
            if pct >= 80 { self = .critical } else if pct >= 50 { self = .warning } else { self = .normal }
        }

        var glyph: Character {
            switch self {
            case .critical: "▲"
            case .warning: "△"
            case .normal: " "
            }
        }

        func colorIndex(for style: CLITheme) -> Int {
            switch self {
            case .normal:
                switch style {
                case .lunar: 189
                case .deck, .bonsai: 113
                default: 121
                }
            case .warning: 221
            case .critical: 204
            }
        }

        var band: QuotaBand {
            switch self {
            case .critical: .critical
            case .warning: .warning
            case .normal: .healthy
            }
        }
    }

    enum Gauge: Equatable {
        /// Consumed fraction drawn as a bar with a percent.
        case bar(Double)
        /// Text in the bar's place (`no limit`, `$1.25 spent`); never counted in the severity line.
        case text(String)
    }

    enum Line: Equatable {
        case row(name: String, gauge: Gauge, label: String, reset: String?, money: String?)
        case problem(name: String, word: String)
    }

    // MARK: - Header

    static func headerTotals(_ report: UsageReport, timeZone: TimeZone) -> String {
        let totals = report.totals
        // Calendar math, not DateFormatter: the formatter's cold ICU load costs ~0.5 ms per `aub` run.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = calendar.dateComponents([.hour, .minute], from: report.asOf)
        let clock = String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
        return "today \(CLIFormat.usd(totals.costUSD)) spent · \(siTokens(totals.tokens)) tok · \(clock)"
    }

    static func severityLine(_ lines: [Line]) -> String {
        var critical = 0, warning = 0, unavailable = 0
        for line in lines {
            switch line {
            case .row(_, .bar(let f), _, _, _):
                switch Severity(f) {
                case .critical: critical += 1
                case .warning: warning += 1
                case .normal: break
                }
            case .row: break
            case .problem: unavailable += 1
            }
        }
        return "\(critical) at ≥80% · \(warning) at 50–79% · \(unavailable) unavailable"
    }

    /// `232.4M`; below 1000 the plain count.
    static func siTokens(_ n: Int) -> String {
        if n < 1_000 { return "\(n)" }
        // Round before picking the unit so 999_950 is `1.0M`, not `1000.0K`.
        for (scale, unit) in [(1e3, "K"), (1e6, "M")] {
            let x = (Double(n) / scale * 10).rounded() / 10
            if x < 1_000 { return String(format: "%.1f", x) + unit }
        }
        return String(format: "%.1fB", Double(n) / 1e9)
    }

    // MARK: - Usage view rows

    static func usageLines(_ p: ProviderReport, now: Date) -> [Line] {
        let name = label(for: p)
        guard let snap = p.snapshot else {
            return [.problem(name: name, word: problemWord(p) ?? "unavailable")]
        }
        var lines: [Line]
        if p.id == .claude, let accounts = snap.accounts, !accounts.isEmpty {
            // Header row with the combined cost, then one indented row per account.
            lines = [.row(name: name, gauge: .text(""), label: "", reset: nil, money: spent(snap.costTodayUSD))]
            for account in accountsInOrder(snap) {
                let (gauge, windowLabel, reset) = claudeWindow(account.value.quotaGlance.active, now: now)
                lines.append(.row(name: account.name, gauge: gauge, label: windowLabel, reset: reset, money: spent(account.value.costTodayUSD)))
            }
        } else if p.id == .codex, let accounts = snap.accounts, accounts.count >= 2 {
            // Header spend only. Each child is its 5-hour primary, not max(primary, secondary).
            lines = [.row(name: name, gauge: .text(""), label: "", reset: nil, money: spent(snap.costTodayUSD))]
            for account in codexAccountsInOrder(snap) {
                lines.append(codexUsageLine(account, p, snap, now: now))
            }
        } else {
            let (gauge, windowLabel, reset) = worstWindow(p, snap, now: now)
            lines = [.row(name: name, gauge: gauge, label: windowLabel, reset: reset, money: money(p, snap))]
        }
        if let word = problemWord(p) {
            lines.append(.problem(name: name, word: word))
        }
        return lines
    }

    /// Most-used window of a provider as (gauge, label, reset column).
    static func worstWindow(_ p: ProviderReport, _ snap: UsageSnapshot, now: Date) -> (Gauge, String, String?) {
        if p.id == .claude, snap.quotaGlance.hasAnyWindow {
            return claudeWindow(snap.quotaGlance.active, now: now)
        }
        if p.id == .openrouter {
            guard let q = snap.quota else { return (.text("no limit"), "", nil) }
            return (.bar(q.fraction), "credits", nil)
        }
        if p.id == .grok, snap.quota == nil, snap.quotaWindows?.contains(where: { $0.utilization != nil }) != true {
            if let cost = snap.costTodayUSD {
                return (.text("\(CLIFormat.usd(cost)) spent"), "", nil)
            }
            if let left = snap.balanceUSD {
                return (.text("\(CLIFormat.usd(left)) left"), "", nil)
            }
        }
        let windows = (snap.quotaWindows ?? []).filter { $0.utilization != nil }
        if let w = windows.max(by: { $0.utilization! < $1.utilization! }) {
            return (.bar(w.utilization!), windowLabel(w, p, snap), resetColumn(w.resetsAt, now: now))
        }
        if let q = snap.displayedQuota {
            return (.bar(q.fraction), "", nil)
        }
        return (.text("no limit"), "", nil)
    }

    static func claudeWindow(_ window: QuotaGlance.Window?, now: Date) -> (Gauge, String, String?) {
        guard let window, let u = window.utilization else { return (.text("no limit"), "", nil) }
        return (.bar(u), window.period.rawValue, resetColumn(window.resetsAt, now: now))
    }

    static func resetColumn(_ date: Date?, now: Date) -> String {
        "↻ " + (date.map { CLIFormat.resetCountdown(until: $0, now: now) } ?? "unknown")
    }

    /// Window label: length-derived (`5h`, `7d`) when known, Grok's billing
    /// period, else the provider's window name.
    static func windowLabel(_ w: QuotaWindow, _ p: ProviderReport, _ snap: UsageSnapshot) -> String {
        if p.id == .antigravity { return w.name }
        if let d = w.duration, d > 0 {
            let s = Int(d)
            if s % 86_400 == 0 { return "\(s / 86_400)d" }
            if s % 3_600 == 0 { return "\(s / 3_600)h" }
            return "\(max(1, s / 60))m"
        }
        if p.id == .grok, let period = snap.raw["period"], !period.isEmpty, period.count <= 10 {
            return period
        }
        return w.name
    }

    static func money(_ p: ProviderReport, _ snap: UsageSnapshot) -> String? {
        switch p.id {
        case .grok:
            if snap.quota != nil || snap.quotaWindows?.contains(where: { $0.utilization != nil }) == true {
                return spent(snap.costTodayUSD) ?? snap.balanceUSD.map { "\(CLIFormat.usd($0)) left" } ?? "no cost data"
            }
            if snap.costTodayUSD != nil {
                return snap.balanceUSD.map { "\(CLIFormat.usd($0)) left" }
            }
            if let left = snap.balanceUSD { return "\(CLIFormat.usd(left)) left" }
            return "no cost data"
        case .openrouter:
            return snap.balanceUSD.map { "\(CLIFormat.usd($0)) left" }
        default:
            return spent(snap.costTodayUSD)
        }
    }

    static func spent(_ cost: Decimal?) -> String? {
        cost.map { "\(CLIFormat.usd($0)) spent" }
    }

    /// Word for a provider in trouble, `nil` when healthy (V17).
    static func problemWord(_ p: ProviderReport) -> String? {
        let degraded = p.snapshot?.raw["note"] == ThresholdEngine.degradedTag
        switch p.status {
        case .unauthenticated: return "unauthenticated"
        case .stale: return "stale"
        case .error, .notRunning: return "unavailable"
        case .ok, .disabled: return degraded || p.snapshot == nil ? "unavailable" : nil
        }
    }

    /// Codex logins alphabetically, each named `  <account>`, with `●` on the
    /// highest primary. A login with no primary fraction gets no mark.
    static func codexAccountsInOrder(_ snap: UsageSnapshot) -> [(name: String, value: UsageSnapshot.AccountUsage)] {
        let marked = CodexLoginDiscovery.markedAccountName(snap.accounts ?? [])
        return (snap.accounts ?? []).sorted { $0.name < $1.name }.map { account in
            ("  " + account.name + (account.name == marked ? "●" : ""), account)
        }
    }

    /// Primary bar, or a problem line when that login has no primary fraction.
    static func codexUsageLine(
        _ account: (name: String, value: UsageSnapshot.AccountUsage),
        _ p: ProviderReport,
        _ snap: UsageSnapshot,
        now: Date
    ) -> Line {
        guard let primary = account.value.quotaWindows?.first(where: { $0.name == "primary" }),
              let fraction = primary.utilization
        else {
            return .problem(name: account.name, word: "unavailable")
        }
        return .row(
            name: account.name,
            gauge: .bar(fraction),
            label: windowLabel(primary, p, snap),
            reset: resetColumn(primary.resetsAt, now: now),
            money: nil
        )
    }

    static func codexQuotaWindows(_ account: UsageSnapshot.AccountUsage) -> [QuotaWindow] {
        let windows = account.quotaWindows ?? []
        return ["primary", "secondary"].compactMap { name in windows.first { $0.name == name } }
    }

    /// Claude accounts alphabetically, each named `  <account>` with `●` on the
    /// active-constraint account (V16).
    static func accountsInOrder(_ snap: UsageSnapshot) -> [(name: String, value: UsageSnapshot.AccountUsage)] {
        let active = snap.quotaGlance.active?.accountName
        return (snap.accounts ?? []).sorted { $0.name < $1.name }.map { account in
            ("  " + account.name + (account.name == active ? "●" : ""), account)
        }
    }

    // MARK: - Quota view rows

    static func quotaLines(_ p: ProviderReport, now: Date) -> [Line] {
        let name = label(for: p)
        guard let snap = p.snapshot else {
            return [.problem(name: name, word: problemWord(p) ?? "unavailable")]
        }
        if p.id == .codex, let accounts = snap.accounts, accounts.count >= 2 {
            var lines: [Line] = [.row(name: name, gauge: .text(""), label: "", reset: nil, money: nil)]
            for account in codexAccountsInOrder(snap) {
                let windows = codexQuotaWindows(account.value)
                if windows.isEmpty {
                    lines.append(.problem(name: account.name, word: "unavailable"))
                    continue
                }
                for (index, window) in windows.enumerated() {
                    let gauge: Gauge = window.utilization.map { .bar($0) } ?? .text("no limit")
                    lines.append(.row(
                        name: index == 0 ? account.name : "",
                        gauge: gauge,
                        label: windowLabel(window, p, snap),
                        reset: resetColumn(window.resetsAt, now: now),
                        money: nil
                    ))
                }
            }
            if let word = problemWord(p) {
                lines.append(.problem(name: name, word: word))
            }
            return lines
        }
        var rows: [(name: String, gauge: Gauge, label: String, reset: String?)] = []
        if p.id == .claude, let accounts = snap.accounts, !accounts.isEmpty {
            rows.append((name, .text(""), "", nil))
            for account in accountsInOrder(snap) {
                let glance = account.value.quotaGlance
                let windows = [glance.fiveHours, glance.sevenDays].compactMap { $0 }
                guard !windows.isEmpty else {
                    rows.append((account.name, .text("no limit"), "", nil))
                    continue
                }
                for (i, window) in windows.enumerated() {
                    let (gauge, windowLabel, reset) = claudeWindow(window, now: now)
                    rows.append((i == 0 ? account.name : "", gauge, windowLabel, reset))
                }
            }
        } else if p.id == .claude, snap.quotaGlance.hasAnyWindow {
            let glance = snap.quotaGlance
            for window in [glance.fiveHours, glance.sevenDays].compactMap({ $0 }) {
                let (gauge, windowLabel, reset) = claudeWindow(window, now: now)
                rows.append((rows.isEmpty ? name : "", gauge, windowLabel, reset))
            }
        } else if p.id == .openrouter {
            let (gauge, windowLabel, reset) = worstWindow(p, snap, now: now)
            rows.append((name, gauge, windowLabel, reset))
            if let spend = snap.periodSpendUSD {
                for (period, amount) in [("day", spend.day), ("week", spend.week), ("month", spend.month)] {
                    rows.append(("", .text("\(CLIFormat.usd(amount)) spent"), period, nil))
                }
            }
        } else if let windows = snap.quotaWindows, !windows.isEmpty {
            for w in windows {
                let gauge: Gauge = w.utilization.map { .bar($0) } ?? .text("no limit")
                rows.append((rows.isEmpty ? name : "", gauge, windowLabel(w, p, snap), resetColumn(w.resetsAt, now: now)))
            }
        } else {
            let (gauge, windowLabel, reset) = worstWindow(p, snap, now: now)
            rows.append((name, gauge, windowLabel, reset))
        }
        var lines = rows.map { Line.row(name: $0.name, gauge: $0.gauge, label: $0.label, reset: $0.reset, money: nil) }
        if let word = problemWord(p) {
            lines.append(.problem(name: name, word: word))
        }
        return lines
    }

    // MARK: - Local line

    static func localItems(_ locals: [ProviderReport]) -> [String] {
        locals.compactMap { p in
            if let msg = p.placeholderMessage, !msg.isEmpty { return nil }
            let name = label(for: p)
            let raw = p.snapshot?.raw ?? [:]
            if raw["loadingModel"] == "true" { return "◐ \(name) loading" }
            switch p.status {
            case .notRunning: return "○ \(name) stopped"
            case .ok:
                let count = Int(raw["modelCount"] ?? "") ?? 0
                guard count > 0 else { return "○ \(name) idle" }
                let model = raw["modelName"].map { " \($0)" } ?? ""
                return "● \(name)\(model)" + (count > 1 ? " +\(count - 1)" : "")
            default: return "○ \(name) unavailable"
            }
        }
    }

    /// `  local ` then items two spaces apart, wrapping onto indented lines.
    static func localLines(_ items: [String], width: Int) -> [String] {
        let prefix = "  local "
        let indent = String(repeating: " ", count: prefix.count)
        var lines: [String] = []
        var current = prefix
        for item in items {
            let fresh = current == prefix || current == indent
            let candidate = fresh ? current + item : current + "  " + item
            if !fresh, candidate.count > width {
                lines.append(current)
                current = indent + item
            } else {
                current = candidate
            }
        }
        lines.append(current)
        return lines
    }

    // MARK: - Labels and order

    static let shortLabels: [ProviderID: String] = [
        .openrouter: "OpenRouter", .claude: "Claude", .codex: "Codex",
        .grok: "Grok", .piLocal: "Local Llama", .ollama: "Ollama", .ollamaCloud: "Ollama Cloud", .lmstudio: "LM Studio", .llamacpp: "llama.cpp",
    ]

    static func label(for p: ProviderReport) -> String {
        shortLabels[p.id] ?? p.displayName
    }

    static func dim(_ text: String, color: Bool) -> String {
        color ? "\u{001B}[2m\(text)\(CLIFormat.ansiReset)" : text
    }

    // MARK: - Layout

    /// Column widths for one render, fitted to the available width (V19).
    struct Layout {
        var nameWidth: Int
        var barWidth: Int
        let labelWidth: Int
        let resetWidth: Int
        let moneyWidth: Int

        /// Bar cells + space + right-aligned percent.
        var gaugeWidth: Int { barWidth + 5 }

        var totalWidth: Int { width(name: nameWidth, bar: barWidth) }

        func width(name: Int, bar: Int) -> Int {
            var w = 2 + name + 1 + bar + 5
            if labelWidth > 0 { w += 1 + labelWidth }
            if resetWidth > 0 { w += 1 + resetWidth }
            if moneyWidth > 0 { w += 2 + moneyWidth }
            return w
        }

        static func fit(_ lines: [Line], width: Int?) -> Layout {
            var names: [String] = [], labels = [0], resets = [0], money = [0], texts = [0]
            for line in lines {
                switch line {
                case let .row(name, gauge, label, reset, m):
                    names.append(name)
                    labels.append(label.count)
                    resets.append(reset?.count ?? 0)
                    money.append(m?.count ?? 0)
                    if case .text(let t) = gauge { texts.append(t.count) }
                case let .problem(name, _):
                    names.append(name)
                }
            }
            let longestName = names.map(\.count).max() ?? 0
            // Text gauges (`$31.40 spent`) must fit where the bar and percent go.
            let barFloor = max(minBarWidth, (texts.max() ?? 0) - 5)
            var layout = Layout(
                nameWidth: baseNameWidth,
                barWidth: max(baseBarWidth, barFloor),
                labelWidth: labels.max() ?? 0,
                resetWidth: resets.max() ?? 0,
                moneyWidth: money.max() ?? 0
            )
            guard let width else { return layout }
            if width > layout.totalWidth {
                var extra = width - layout.totalWidth
                let grow = min(extra, max(0, longestName - layout.nameWidth))
                layout.nameWidth += grow
                extra -= grow
                layout.barWidth = min(maxBarWidth, layout.barWidth + extra)
            } else {
                while layout.totalWidth > width, layout.barWidth > barFloor {
                    layout.barWidth -= 1
                }
                while layout.totalWidth > width, layout.nameWidth > minNameWidth {
                    layout.nameWidth -= 1
                }
            }
            return layout
        }

        var deckScale: String {
            var ticks = Array(repeating: Character(" "), count: barWidth)
            ticks[0] = "0"
            ticks.replaceSubrange((barWidth - 3)..., with: "100")
            if barWidth >= 18 {
                for step in 1...3 {
                    let start = step * barWidth / 4 - 1
                    ticks.replaceSubrange(start..<(start + 2), with: String(25 * step))
                }
            }
            return String(repeating: " ", count: nameWidth + 3) + String(ticks)
        }

        private func meter(_ fraction: Double, style: CLITheme, severity: Severity, color: Bool) -> String {
            func paint(_ text: String, _ code: Int) -> String {
                MeterPalette.paint(text, code: code, color: color)
            }
            func cells(_ symbol: String, _ count: Int, _ code: Int) -> String {
                paint(String(repeating: symbol, count: count), code)
            }
            let n = Int((min(max(fraction, 0), 1) * Double(barWidth)).rounded())
            let empty = barWidth - n
            switch style {
            case .compact, .classic:
                let blocks = CLIFormat.eighthBar(consumed: fraction, width: barWidth)
                return CLIFormat.paint(blocks.fill, band: severity.band, color: color)
                    + CLIFormat.paint(blocks.track, band: .none, color: color)
            case .prism:
                let blocks = CLIFormat.eighthBar(consumed: fraction, width: barWidth)
                return MeterPalette.gradient(blocks.fill, width: barWidth, color: color)
                    + cells("·", blocks.track.count, 243)
            case .arcade:
                return cells("▰", n, severity.colorIndex(for: style)) + cells("▱", empty, 243)
            case .lunar:
                let tail = max(0, n - 3)
                return cells("━", tail, 105) + cells("━", max(0, n - tail - 1), 141)
                    + (n > 0 ? paint("◆", 189) : "") + cells("┄", empty, 244)
            case .deck:
                let green = min(n, barWidth / 2)
                let amberEnd = min(n, 4 * barWidth / 5)
                return cells("▮", green, 113) + cells("▮", amberEnd - green, 221)
                    + cells("▮", n - amberEnd, 204) + cells("·", empty, 244)
            case .bonsai:
                var branch = ""
                for start in stride(from: 0, to: n, by: 5) {
                    let leaves = start.isMultiple(of: 2) ? "╱╲╱╲" : "╲╱╲╱"
                    branch += paint(String(leaves.prefix(n - start)), 113)
                    if n - start >= 5 { branch += paint("✿", 218) }
                }
                return branch + cells("·", empty, 244)
            }
        }

        func render(_ line: Line, color: Bool, style: CLITheme = .compact) -> String {
            switch line {
            case let .problem(name, word):
                let text = "! \(fitName(name)) \(word)"
                switch style {
                case .prism, .arcade, .lunar, .deck, .bonsai: return MeterPalette.paint(text, code: 204, color: color)
                case .compact, .classic: return CLIFormat.paint(text, band: .critical, color: color)
                }
            case let .row(name, gauge, label, reset, money):
                var out = ""
                switch gauge {
                case .bar(let fraction):
                    let severity = Severity(fraction)
                    let pct = CLIFormat.percent(fraction)
                    let bar = meter(fraction, style: style, severity: severity, color: color)
                    let glyph: String
                    let percentage: String
                    if style == .compact {
                        glyph = CLIFormat.paint(String(severity.glyph), band: severity.band, color: color)
                        percentage = pct
                    } else {
                        let code = severity.colorIndex(for: style)
                        glyph = MeterPalette.paint(String(severity.glyph), code: code, color: color)
                        percentage = MeterPalette.paint(pct, code: code, color: color)
                    }
                    out = "\(glyph) \(fitName(name)) \(bar) "
                        + String(repeating: " ", count: max(0, 4 - pct.count)) + percentage
                case .text(let text):
                    // Pad outside the ANSI span so the trailing-space trim below reaches it.
                    let renderedText: String
                    switch style {
                    case .prism, .arcade, .lunar, .deck, .bonsai: renderedText = MeterPalette.paint(text, code: 243, color: color)
                    case .compact, .classic: renderedText = CLIFormat.paint(text, band: .none, color: color)
                    }
                    out = "  \(fitName(name)) " + renderedText + String(repeating: " ", count: max(0, gaugeWidth - text.count))
                }
                if labelWidth > 0 { out += " " + CLIFormat.pad(label, to: labelWidth) }
                if resetWidth > 0 { out += " " + CLIFormat.pad(reset ?? "", to: resetWidth) }
                if moneyWidth > 0, let money {
                    out += "  " + String(repeating: " ", count: max(0, moneyWidth - money.count)) + money
                }
                while out.last == " " { out.removeLast() }
                return out
            }
        }

        func fitName(_ name: String) -> String {
            if name.count <= nameWidth { return CLIFormat.pad(name, to: nameWidth) }
            return String(name.prefix(nameWidth - 1)) + "…"
        }
    }
}
