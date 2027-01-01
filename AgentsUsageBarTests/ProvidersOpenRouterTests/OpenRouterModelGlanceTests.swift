import AppKit
import SwiftUI
import Testing
@testable import AgentsUsageBar

@Suite("OpenRouter model glance")
struct OpenRouterModelGlanceTests {

    private static func response(_ rows: [(date: String, model: String, usage: String)]) throws -> OpenRouterActivityResponse {
        let items = rows.map {
            """
            {"date": "\($0.date)", "model": "\($0.model)", "usage": \($0.usage), "prompt_tokens": 1, "completion_tokens": 1}
            """
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(
            OpenRouterActivityResponse.self, from: Data("{\"data\": [\(items.joined(separator: ","))]}".utf8))
    }

    /// Seven models, one per day back from 2026-10-20, costing 7 down to 1.
    private static func sample() throws -> OpenRouterActivityResponse {
        try response((1...7).map { (String(format: "2026-10-%02d", 21 - $0), "vendor-\($0)/model-\($0)", "\(8 - $0)") })
    }

    private static func instant(_ text: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: text))
    }

    @Test("Shows the five costliest models and puts the rest in one remainder")
    func topModels() throws {
        let glance = try #require(try OpenRouterModelGlance.all(response: Self.sample(), utcToday: "2026-10-21")[.days7])
        #expect(glance.total == 28)
        #expect(glance.rows.map(\.name) == ["model-1", "model-2", "model-3", "model-4", "model-5"])
        #expect(glance.rows.first?.vendor == "vendor-1/")
        #expect(glance.rows.first?.share == 0.25)
        #expect(glance.moreCount == 2)
        #expect(glance.moreCredits == 3)
    }

    @Test("Each range covers that many completed UTC days and never today")
    func ranges() throws {
        let rows = try Self.response([
            ("2026-10-21", "v/today", "50"), ("2026-10-20", "v/a", "1"),
            ("2026-10-14", "v/b", "2"), ("2026-10-13", "v/c", "4"), ("2026-09-21", "v/d", "8"),
        ])
        let glances = OpenRouterModelGlance.all(response: rows, utcToday: "2026-10-21")
        #expect(glances[.yesterday]?.dates == ["2026-10-20"])
        #expect(glances[.yesterday]?.total == 1)
        #expect(glances[.days7]?.dates.first == "2026-10-14")
        #expect(glances[.days7]?.total == 3)
        #expect(glances[.days30]?.dates.first == "2026-09-21")
        #expect(glances[.days30]?.total == 15)
    }

    @Test("Free models have no share, and a slug without a vendor keeps its whole name")
    func freeAndBareNames() throws {
        let rows = try Self.response([("2026-10-20", "bare", "0")])
        let row = try #require(OpenRouterModelGlance.all(response: rows, utcToday: "2026-10-21")[.yesterday]?.rows.first)
        #expect(row.share == 0)
        #expect(row.vendor.isEmpty)
        #expect(row.name == "bare")
    }

    /// Answers with each body in turn, then repeats the last.
    private actor Server {
        private var bodies: [OpenRouterActivityResponse]
        private(set) var fetches = 0

        init(bodies: [OpenRouterActivityResponse]) { self.bodies = bodies }

        func fetch() -> OpenRouterActivityResponse {
            fetches += 1
            return bodies.count > 1 ? bodies.removeFirst() : bodies[0]
        }
    }

    @Test("A response without yesterday is fetched again after 15 minutes, a complete one is kept")
    func latePublishedDay() async throws {
        var now = try Self.instant("2026-10-21T00:01:00Z")
        let server = Server(bodies: [try Self.response([]), try Self.sample()])
        let loader = OpenRouterActivity(clock: VirtualClock { now }) { await server.fetch() }
        #expect(try await loader.glances()[.yesterday]?.total == 0)
        now.addTimeInterval(14 * 60)
        _ = try await loader.glances()
        #expect(await server.fetches == 1)
        now.addTimeInterval(60)
        #expect(try await loader.glances()[.yesterday]?.total == 7)
        now.addTimeInterval(6 * 60 * 60)
        _ = try await loader.glances()
        #expect(await server.fetches == 2)
    }

    // MARK: - In the popover

    @MainActor
    private static func panel(_ loader: OpenRouterActivity?) -> (NSPanel, NSView) {
        let store = AggregateStore(
            registry: [], clock: SystemClock(), cache: NoopCacheStore(),
            thresholds: ThresholdEngine(), notifications: NoopNotificationManager())
        store.seedPlaceholder(providerID: .openrouter, displayName: "OpenRouter", status: .unauthenticated)
        let host = NSHostingView(rootView: PopoverRootView().environment(store).environment(\.openRouterActivity, loader))
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 10),
            styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        return (panel, host)
    }

    @MainActor
    private static func click(_ panel: NSPanel, fromTop y: CGFloat) throws {
        let point = NSPoint(x: 120, y: panel.frame.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
    }

    @MainActor
    @Test("Models starts collapsed; clicking it grows the panel by the list, and again restores it",
          .enabled(if: NSScreen.main != nil, "needs a display"))
    func expandInPopover() async throws {
        let utc = DayKeyOwner(timeZone: .gmt)
        let yesterday = try #require(utc.key(utc.today(), addingDays: -1))
        let body = try Self.response([(yesterday, "vendor/model-a", "3"), (yesterday, "vendor/model-b", "1")])
        let (panel, host) = Self.panel(OpenRouterActivity(clock: SystemClock()) { body })
        defer { panel.close() }
        // Clicks reach SwiftUI only in an ordered-in window; keep it invisible and inactive.
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        func settledHeight() async throws -> CGFloat {
            panel.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            panel.layoutIfNeeded()
            return host.fittingSize.height
        }
        let collapsed = try await settledHeight()
        // The Models line is the only control at this x, so walk down until it answers.
        var y: CGFloat = 50
        var expanded = collapsed
        while expanded == collapsed, y < collapsed {
            try Self.click(panel, fromTop: y)
            expanded = try await settledHeight()
            if expanded == collapsed { y += 10 }
        }
        // The first growth can be the loading message; give the list time to replace it.
        for _ in 0..<20 where expanded <= collapsed + 100 { expanded = try await settledHeight() }
        #expect(expanded > collapsed + 100, "collapsed \(collapsed)pt, expanded \(expanded)pt")
        #expect(abs(panel.contentMinSize.height - expanded) < 1, "panel \(panel.contentMinSize.height)pt")
        try Self.click(panel, fromTop: y)
        for _ in 0..<20 where expanded != collapsed { expanded = try await settledHeight() }
        #expect(expanded == collapsed)
    }
}
