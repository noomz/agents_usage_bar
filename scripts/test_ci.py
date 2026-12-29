import unittest

from check_app_security import check
from ci_native import native_tests


class NativeTests(unittest.TestCase):
    def test_routing(self):
        for paths, expected in [
            (['README.md', 'docs/diagram.png'], (False, False)),
            (['AgentsUsageBar/UI/View.swift', 'README.md'], (True, False)),
            (['AgentsUsageBarTests/UITests/ViewTests.swift'], (True, False)),
            (['cli/cmd/aub/main.go', 'scripts/install.sh'], (False, True)),
            (['cli/internal/fleet/sync.go'], (True, True)),
            (['AgentsUsageBar/Resources/providers.json'], (True, True)),
            (['AgentsUsageBarTests/CLITests/Golden/report.txt'], (True, True)),
            (['AgentsUsageBarTests/ConfigTests/Fixtures/a.toml'], (True, True)),
            (['cli/go.mod', 'AgentsUsageBar.xctestplan'], (True, True)),
            (['.github/workflows/ci.yml'], (True, True)),
            ([], (True, True)),
        ]:
            with self.subTest(paths=paths):
                self.assertEqual(native_tests(paths), expected)


class AppSecurityTests(unittest.TestCase):
    def test_rejects_unsafe_settings(self):
        network = 'com.apple.security.network.client'
        ent = {network: True}
        info = {'NSAppTransportSecurity': {'NSAllowsLocalNetworking': True}}
        project = ('ENABLE_HARDENED_RUNTIME = YES; ENABLE_APP_SANDBOX = NO; '
                   'CLANG_COVERAGE_MAPPING = NO; CLANG_ENABLE_CODE_COVERAGE = NO;')
        check(ent, info, project)
        for bad in [{}, {network: False}, {network: 'true'}, {**ent, 'com.apple.security.app-sandbox': True}]:
            with self.assertRaises(SystemExit):
                check(bad, info, project)
        with self.assertRaises(SystemExit):
            check(ent, {}, project)
        for override in ['ENABLE_HARDENED_RUNTIME = NO;', 'ENABLE_APP_SANDBOX = YES;',
                         'CLANG_COVERAGE_MAPPING = YES;', 'CLANG_ENABLE_CODE_COVERAGE = YES;']:
            with self.subTest(override=override), self.assertRaises(SystemExit):
                check(ent, info, project + override)


if __name__ == '__main__':
    unittest.main()
