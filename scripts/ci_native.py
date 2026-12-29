#!/usr/bin/env python3
"""Select native tests for a PR merge commit. Unknown or missing changes run both."""
import subprocess
import sys


def native_tests(paths):
    swift = darwin = False
    for path in paths:
        if path.startswith('docs/') or ('/' not in path and path.endswith('.md')):
            continue
        if path.startswith('cli/internal/fleet/'):
            return True, True  # SPEC C7 requires Build and test on Fleet slices.
        if path.startswith('cli/') or path in ('scripts/install.sh', 'scripts/check-install.sh'):
            darwin = True
        elif path.startswith(('AgentsUsageBar/Resources/', 'AgentsUsageBarTests/CLITests/Golden/',
                              'AgentsUsageBarTests/ConfigTests/Fixtures/')):
            return True, True  # Go tests also consume app resources and Swift fixtures.
        elif path.startswith(('AgentsUsageBar/', 'AgentsUsageBarTests/', 'AgentsUsageBar.xcodeproj/')) or path == 'AgentsUsageBar.xctestplan':
            swift = True
        else:
            return True, True
    return (swift, darwin) if paths else (True, True)


if __name__ == '__main__':
    paths = []
    if sys.argv[1] == 'pull_request':
        # Checkout uses the synthetic merge commit. Include both sides of renames.
        diff = subprocess.check_output(['git', 'diff', '--no-renames', '--name-only', '-z', 'HEAD^1', 'HEAD'])
        paths = diff.decode(errors='surrogateescape').split('\0')[:-1]
    swift, darwin = native_tests(paths)
    print(f'swift={str(swift).lower()}')
    print(f'darwin={str(darwin).lower()}')
