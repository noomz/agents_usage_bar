#!/usr/bin/env python3
"""Check source settings, not the signed release artifact (REL-08/REL-09)."""
import plistlib
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RESOURCES = ROOT / 'AgentsUsageBar/Resources'


def check(entitlements, info, project):
    network = 'com.apple.security.network.client'
    if set(entitlements) != {network} or entitlements[network] is not True:
        raise SystemExit(f'Entitlements.plist must contain only {network} = true')
    if info.get('NSAppTransportSecurity', {}).get('NSAllowsLocalNetworking') is not True:
        raise SystemExit('Info.plist must allow local networking under NSAppTransportSecurity')

    settings = {
        'ENABLE_HARDENED_RUNTIME': 'YES',
        'ENABLE_APP_SANDBOX': 'NO',
        'CLANG_COVERAGE_MAPPING': 'NO',
        'CLANG_ENABLE_CODE_COVERAGE': 'NO',
    }
    for key, expected in settings.items():
        values = re.findall(rf'\b{key}\s*=\s*([^;]+);', project)
        if not values or any(value.strip() != expected for value in values):
            raise SystemExit(f'project.pbxproj must set {key} = {expected} without overrides')


if __name__ == '__main__':
    check(plistlib.loads((RESOURCES / 'Entitlements.plist').read_bytes()),
          plistlib.loads((RESOURCES / 'Info.plist').read_bytes()),
          (ROOT / 'AgentsUsageBar.xcodeproj/project.pbxproj').read_text())
    print('OK: entitlements, ATS, hardened runtime, sandbox and coverage settings')
