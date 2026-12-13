import Testing
@testable import AgentsUsageBar

@Suite("ProviderIDGrokTests")
struct ProviderIDGrokTests {

    @Test func rawValue_is_grok() {
        #expect(ProviderID.grok.rawValue == "grok")
    }

    @Test func displayHint_is_Grok() {
        #expect(ProviderID.grok.displayHint == "Grok")
    }

    @Test func allKnown_includes_grok_after_antigravity() {
        #expect(ProviderID.allKnown.contains(.grok))
        let antigravity = ProviderID.allKnown.firstIndex(of: .antigravity)
        let grok = ProviderID.allKnown.firstIndex(of: .grok)
        #expect(antigravity != nil && grok != nil)
        #expect(grok! == antigravity! + 1)
    }

    @Test func grok_is_not_local() {
        #expect(ProviderID.localIDs.contains(.grok) == false)
    }

    @Test func contributesToTodayTotal() {
        #expect(ProviderID.grok.contributesToTodayTotal)
    }
}
