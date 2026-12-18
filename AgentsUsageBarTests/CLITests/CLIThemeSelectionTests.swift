import Foundation
import Testing
@testable import AgentsUsageBar

@Suite("CLITheme selection")
struct CLIThemeSelectionTests {

    private func resolve(
        flag: CLITheme? = nil,
        env: String? = nil,
        setting: CLITheme? = nil
    ) -> Result<CLITheme.Selection, AUBParseError> {
        CLITheme.resolve(flag: flag, env: { env }, setting: { setting })
    }

    @Test("precedence flag > env > setting > compact")
    func precedence() {
        #expect(try! resolve(flag: .classic, env: "compact", setting: .compact).get()
                == .init(theme: .classic, source: .flag))
        #expect(try! resolve(env: "classic", setting: .compact).get()
                == .init(theme: .classic, source: .env))
        #expect(try! resolve(setting: .classic).get() == .init(theme: .classic, source: .setting))
        #expect(try! resolve().get() == .init(theme: .compact, source: .default))
        #expect(try! resolve(flag: .prism).get().theme == .prism)
        #expect(try! resolve(env: "ARCADE").get().theme == .arcade)
    }

    @Test("empty AUB_THEME counts as unset")
    func emptyEnv() {
        #expect(try! resolve(env: "", setting: .classic).get() == .init(theme: .classic, source: .setting))
    }

    @Test("env is case-insensitive")
    func envCase() {
        #expect(try! resolve(env: "CLASSIC").get().theme == .classic)
    }

    @Test("invalid AUB_THEME errors with prefix")
    func invalidEnv() {
        let result = resolve(env: "fancy", setting: .classic)
        #expect(result == .failure(.unknownThemeEnv("fancy")))
        #expect(AUBParseError.unknownThemeEnv("fancy").description
                == "AUB_THEME: unknown CLI theme 'fancy'; expected compact|classic|prism|arcade|lunar|deck|bonsai")
    }

    @Test("lower sources are not read when a higher one wins")
    func lazy() {
        var envReads = 0
        var settingReads = 0
        _ = CLITheme.resolve(
            flag: .classic,
            env: { envReads += 1; return "compact" },
            setting: { settingReads += 1; return .compact }
        )
        #expect(envReads == 0 && settingReads == 0)
        _ = CLITheme.resolve(
            flag: nil,
            env: { envReads += 1; return "classic" },
            setting: { settingReads += 1; return .compact }
        )
        #expect(envReads == 1 && settingReads == 0)
    }

    @Test("themes text listing")
    func listText() {
        let text = CLITheme.renderList(active: .init(theme: .prism, source: .env))
        #expect(text == [
            "  compact  One row per provider with severity glyphs (default)",
            "  classic  Original multi-line layout",
            "● prism    Spectrum bars with a gradient header",
            "  arcade   Pixel robot with tiled quota meters",
            "  lunar    Moonlit peaks and comet trails",
            "  deck     Tape reels and segmented level meters",
            "  bonsai   Flowering branches with petal markers",
            "active: prism (from AUB_THEME)",
            "",
        ].joined(separator: "\n"))
        let byDefault = CLITheme.renderList(active: .init(theme: .compact, source: .default))
        #expect(byDefault.hasPrefix("● compact  "))
        #expect(byDefault.hasSuffix("active: compact (from default)\n"))
    }

    @Test("themes JSON listing")
    func listJSON() throws {
        let json = try CLITheme.renderListJSON(active: .init(theme: .prism, source: .env))
        #expect(json == #"{"active":"prism","source":"env","themes":[{"default":true,"description":"One row per provider with severity glyphs","name":"compact"},{"default":false,"description":"Original multi-line layout","name":"classic"},{"default":false,"description":"Spectrum bars with a gradient header","name":"prism"},{"default":false,"description":"Pixel robot with tiled quota meters","name":"arcade"},{"default":false,"description":"Moonlit peaks and comet trails","name":"lunar"},{"default":false,"description":"Tape reels and segmented level meters","name":"deck"},{"default":false,"description":"Flowering branches with petal markers","name":"bonsai"}]}"# + "\n")
    }

    @Test("Meter themes retain report values and hide artwork in narrow headers", arguments: [
        (CLITheme.prism, "▁▂▃▅▇▅▃▂▁", "█▊·"),
        (.arcade, "█ ▀   ▀ █", "▰▱"),
        (.lunar, "▄██▄", "━◆┄"),
        (.deck, "(✳)═══════(✳)", "▮▮·"),
        (.bonsai, "╲━━━╋━━╯", "╱╲╱╲✿"),
    ])
    func meterThemes(_ theme: CLITheme, mark: String, meter: String) {
        func render(_ view: CLIView, width: Int = 80, color: Bool = false) -> String {
            CompactTextRenderer.render(CLIReportFixture.rich(), view: view, color: color, width: width, style: theme)
        }
        let usage = render(.usage)
        let quota = render(.quota)
        #expect(usage.contains(mark))
        #expect(usage.contains(meter))
        #expect(usage.contains("94% credits"))
        #expect(usage.contains("! Grok"))
        #expect(!usage.contains("\u{001B}"))
        #expect(quota.contains("QUOTA"))
        #expect(!quota.contains("today "))
        #expect(!quota.contains("\u{001B}"))
        #expect(!render(.usage, width: 40).contains(mark))
        #expect(render(.usage, color: true).contains("\u{001B}[38;5;204m94%"))
    }

    @Test("Empty and full meters use the same width", arguments: [
        (CLITheme.lunar, "┄┄┄┄┄┄┄┄┄┄", "━━━━━━━━━◆"),
        (.deck, "··········", "▮▮▮▮▮▮▮▮▮▮"),
        (.bonsai, "··········", "╱╲╱╲✿╲╱╲╱✿"),
    ])
    func meterBounds(_ theme: CLITheme, empty: String, full: String) {
        let layout = CompactTextRenderer.Layout.fit([], width: nil)
        func row(_ fraction: Double) -> String {
            layout.render(.row(name: "Codex", gauge: .bar(fraction), label: "5h", reset: nil, money: nil),
                          color: false, style: theme)
        }
        #expect(row(0).contains(empty + "   0%"))
        #expect(row(1).contains(full + " 100%"))
        #expect(row(0).count == row(1).count)
    }

    @Test("help text documents --theme and env")
    func help() {
        #expect(AUBCommand.helpText.contains("  --theme NAME    CLI theme: compact (default) | classic | prism | arcade | lunar | deck | bonsai\n"))
        #expect(AUBCommand.helpText.contains("AUB_THEME"))
        #expect(AUBCommand.helpText.contains("NO_COLOR"))
        #expect(AUBCommand.helpText.contains("aub themes"))
        #expect(AUBCommand.helpText.contains("cli-theme"))
    }
}
