import Testing
@testable import AgentsUsageBar
import Foundation

// MARK: - ConfigStoreCodexTests (Plan 03-08 Task 1)
//
// Plan 03-08 — verifies the env > toml > defaults precedence for the new
// [codex] TOML section (D-17), plus the Phase 1 STATE #22
// "empty env string treated as absent" rule for `CODEX_BEARER_TOKEN`, plus
// D-18 fail-soft (garbage TOML never throws), plus the regression that
// the Phase 1 OpenRouter precedence is unaffected.
//
// Mirrors the helper patterns in `ConfigStoreTests` (temp-file TOML +
// DictionaryEnvReader injection).

@Suite("ConfigStoreCodexTests")
struct ConfigStoreCodexTests {

    // MARK: - Helpers (mirror ConfigStoreTests)

    private func writeTempToml(_ content: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfigStoreCodexTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("config.toml")
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func nonExistentURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfigStoreCodexTests-nonexistent-\(UUID().uuidString)")
            .appendingPathComponent("config.toml")
    }

    // MARK: - Test 1: Empty env + empty TOML → codex enabled (defaults)

    @Test("emptyTomlAndEnv_codexEnabled")
    func emptyTomlAndEnv_codexEnabled() {
        let store = ConfigStore(env: DictionaryEnvReader([:]), tomlPath: nonExistentURL())
        let config = store.load()
        #expect(config.codex.enabled == true)
        #expect(config.codex.bearerOverride == nil)
        #expect(config.codex.sessionWindowDays == 2)
    }

    // MARK: - Test 2: TOML disables codex

    @Test("tomlDisablesCodex")
    func tomlDisablesCodex() throws {
        let tomlURL = try writeTempToml("[codex]\nenabled = false\n")
        let store = ConfigStore(env: DictionaryEnvReader([:]), tomlPath: tomlURL)
        let config = store.load()
        #expect(config.codex.enabled == false)
    }

    // MARK: - Test 3: A retired [gemini] section is ignored

    @Test("retiredGeminiSection_isIgnored")
    func retiredGeminiSection_isIgnored() throws {
        let tomlURL = try writeTempToml("[gemini]\nenabled = false\nproject_id = \"x\"\n[codex]\nenabled = false\n")
        let store = ConfigStore(
            env: DictionaryEnvReader(["GEMINI_PROJECT_ID": "gen-lang-client-7777"]),
            tomlPath: tomlURL
        )
        let config = store.load()
        // The old section neither throws nor stops the sections after it from parsing.
        #expect(config.codex.enabled == false)
    }

    // MARK: - Test 4: Env CODEX_BEARER_TOKEN sets Secret-wrapped override

    @Test("envCodexBearerToken_setsSecretWrappedOverride")
    func envCodexBearerToken_setsSecretWrappedOverride() {
        let store = ConfigStore(
            env: DictionaryEnvReader(["CODEX_BEARER_TOKEN": "FAKE-codex-override"]),
            tomlPath: nonExistentURL()
        )
        let config = store.load()
        // SEC-01: description redacts, but reveal accessor exposes the literal.
        #expect(config.codex.bearerOverride?.description == "<redacted>")
        #expect(config.codex.bearerOverride?.revealForRequest() == "FAKE-codex-override")
    }

    // MARK: - Test 5: Empty env CODEX_BEARER_TOKEN treated as absent (STATE #22)

    @Test("emptyEnvCodexBearerToken_treatedAsAbsent")
    func emptyEnvCodexBearerToken_treatedAsAbsent() {
        let store = ConfigStore(
            env: DictionaryEnvReader(["CODEX_BEARER_TOKEN": ""]),
            tomlPath: nonExistentURL()
        )
        let config = store.load()
        #expect(config.codex.bearerOverride == nil)
    }

    // MARK: - Test 7: Garbage TOML in [codex] → fail-soft, no throw (D-18)

    @Test("garbageTomlInCodex_failsSoft")
    func garbageTomlInCodex_failsSoft() throws {
        // Invalid scalar values + a stray non-key=value line in [codex].
        let tomlURL = try writeTempToml(
            "[codex]\nenabled = not-a-bool\n!!!garbage\n"
        )
        let store = ConfigStore(env: DictionaryEnvReader([:]), tomlPath: tomlURL)
        // D-18: load() never throws. Garbage lines logged + skipped; defaults remain.
        let config = store.load()
        #expect(config.codex.enabled == true)        // unchanged from default
    }

    // MARK: - Test 8: Phase 1 OpenRouter precedence still works (regression)

    @Test("phase1OpenRouterPrecedence_unchanged")
    func phase1OpenRouterPrecedence_unchanged() throws {
        let tomlURL = try writeTempToml(
            "[openrouter]\napi_key = \"toml-loses\"\n[codex]\nenabled = false\n"
        )
        let store = ConfigStore(
            env: DictionaryEnvReader(["OPENROUTER_API_KEY": "env-wins"]),
            tomlPath: tomlURL
        )
        let config = store.load()
        // OpenRouter: env beats TOML (Phase 1 D-17 invariant).
        #expect(config.openrouter.apiKey?.revealForRequest() == "env-wins")
        // Codex: TOML disables it.
        #expect(config.codex.enabled == false)
    }

    // MARK: - Test 9: Codex explicitly enabled via TOML

    @Test("tomlExplicitlyEnablesCodex")
    func tomlExplicitlyEnablesCodex() throws {
        let tomlURL = try writeTempToml(
            "[codex]\nenabled = true\n"
        )
        let store = ConfigStore(env: DictionaryEnvReader([:]), tomlPath: tomlURL)
        let config = store.load()
        #expect(config.codex.enabled == true)
    }

    // MARK: - Test 11: Codex enabled=false in TOML + env bearer set → both honored independently

    @Test("disabledCodexButBearerOverride_bothHonored")
    func disabledCodexButBearerOverride_bothHonored() throws {
        let tomlURL = try writeTempToml("[codex]\nenabled = false\n")
        let store = ConfigStore(
            env: DictionaryEnvReader(["CODEX_BEARER_TOKEN": "advanced-override"]),
            tomlPath: tomlURL
        )
        let config = store.load()
        // Disabled per TOML but the env override is still parsed (composition root
        // is responsible for honoring `enabled` when deciding to register the
        // provider).
        #expect(config.codex.enabled == false)
        #expect(config.codex.bearerOverride?.revealForRequest() == "advanced-override")
    }
}
