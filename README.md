# Agents Usage Bar

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Platform: macOS 14+](https://img.shields.io/badge/platform-macOS%2014%2B-blue)](https://developer.apple.com/macos/)
[![Build: Swift 6.2](https://img.shields.io/badge/Swift-6.2-orange)](https://swift.org)

A macOS menu bar app showing today's AI agent usage across providers — tokens, USD spent, and quota remaining at a glance.

## Screenshot

<!-- TODO(Phase 6 Plan 06-05): replace this placeholder with a real capture of the menu bar popover. This is awaiting the human-gated screenshot capture in Plan 06-05; do NOT fabricate the image. Expected path: docs/screenshots/menubar-popover.png at ~360pt popover width. -->

![Menu bar popover — pending capture in Phase 6 Plan 06-05](docs/screenshots/menubar-popover.png)

_Screenshot pending capture from a release DMG build._

## Notifications

Native macOS banners when a provider crosses a quota threshold, is on pace to exhaust a reset window, or a window rolls over. Toggle each kind in **Settings → Notifications**.

**Pace warning** — current or recent usage would exhaust the window before it resets:

![Codex primary limit at risk](docs/01-primary-limit-at-risk.png)

![Grok billing limit at risk](docs/04-billing-limit-at-risk.png)

**Limit reset** — a window that was at or above the warning threshold is available again:

![Codex primary limit reset](docs/02-primary-limit-reset.png)

**Threshold** — usage crossed the configured quota fraction (default 80%; 100% shown here):

![Claude at 100%](docs/03-provider-usage-threshold.png)

**Coalesced** — several providers crossed the same band on one poll:

![Two providers crossed 100%](docs/05-multiple-providers-crossed-limit.png)

## Status

All v1 functionality (Claude, Codex, OpenRouter, local LLMs, settings + welcome window) is complete; Phase 6 ships ad-hoc-signed DMG distribution (notarization pending Apple Developer Program enrollment), Sparkle auto-update, and OSS hygiene. See [`.planning/ROADMAP.md`](.planning/ROADMAP.md) for phase-by-phase status.

## Install

Releases are currently **not notarized** by Apple: the project isn't enrolled in the paid Apple Developer Program, so builds are ad-hoc signed.

1. Download the latest `AgentsUsageBar-<version>.dmg` from the [GitHub Releases page](https://github.com/noomz/agents_usage_bar/releases).
2. Open the DMG and drag **AgentsUsageBar** into `/Applications`.
3. Launch it. macOS blocks it the first time ("Not Opened" / "cannot be opened"). Click **Done**, not Move to Trash. Then open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**. You only need to do this once. Alternatively, run `xattr -dr com.apple.quarantine /Applications/AgentsUsageBar.app`.
4. Click the gauge icon in the menu bar to see usage by provider. On first launch, the Welcome window shows which providers the app detected and which still need setup.

After that, updates should arrive through **Sparkle**: when a new EdDSA-signed release is published, the app offers to install it the next time it checks the appcast. (v0.1.18 is the first ad-hoc build that launches, so an update from one ad-hoc build to the next has not been tested yet.) The Sparkle public key is pinned in `Info.plist`; see [`docs/entitlements.md`](docs/entitlements.md) for the trust model.

> **Upgrading from v0.1.4–v0.1.17:** those DMGs crashed at launch ([#15](https://github.com/noomz/agents_usage_bar/issues/15)), so they can't auto-update. Download **v0.1.18 or later** by hand and replace the app.

To build and install from source without an Apple certificate, run `scripts/build-local.sh`. It asks where to install: `/Applications` by default, `~/Applications`, or any directory. `--dest <dir>` skips the question.

**Requirements:** macOS 14 Sonoma or newer.

## Privacy

**Agents Usage Bar is privacy-first by design.**

- **No telemetry. No analytics. No crash-reporter uploads. All data stays on your machine.**
- Crashes are written only to the local macOS crash reporter.
- The only network traffic the app makes is **outbound HTTPS to the AI provider APIs you have configured** (Anthropic, OpenAI / Codex, OpenRouter, Ollama Cloud) plus **outbound HTTP to localhost** for the local LLM runtimes you have enabled (Ollama, LM Studio, llama.cpp). For Antigravity, AUB runs `agy` and lets the CLI contact Google. **Local Llama** is a separate spend row. It sums today's tokens and `usage.cost.total` from Pi session JSONL (`~/.pi/agent/sessions`, and `$PI_CODING_AGENT_DIR/sessions` when set) for providers that `models.json` marks local (loopback, LAN, or built-in `llama.cpp`). Cloud ids in the same files are skipped. The llama.cpp menu-bar row still probes `/health`; Local Llama does not.
- **Ollama Cloud** (`ollama.com/api/usage`, `/api/me`) is queried only when you have set `OLLAMA_API_KEY` / `[ollama] api_key`, or signed in with `ollama signin`. In the signed-in case the app reads `~/.ollama/id_ed25519` to sign those two requests the same way the `ollama` CLI does; the key is used in memory only — never logged, cached, or sent. From `/api/me` only the plan name is read. Turn it off with the Settings → Providers toggle (immediate) or `[ollama] cloud = false` (next launch); key and `billing_day` edits apply on the next poll.
- **No Keychain UI in v1.** Credentials are read from environment variables and existing CLI config files (e.g. `~/.config/agents-usage-bar/config.toml`, which is created with `0600` permissions and warned about if found world-readable). See SEC-03 in [`.planning/REQUIREMENTS.md`](.planning/REQUIREMENTS.md).

This promise is enforced by a deliberately minimal entitlement posture: the app declares **only** `com.apple.security.network.client` (no library-validation bypass, no JIT, no analytics frameworks). Notarized builds run under the Hardened Runtime; the current ad-hoc releases are signed without it, because it would stop the bundled Sparkle framework from loading ([#15](https://github.com/noomz/agents_usage_bar/issues/15)). See [`docs/entitlements.md`](docs/entitlements.md) for the full why-unsandboxed + what-is-not-declared rationale, and [`SECURITY.md`](SECURITY.md) for the disclosure policy.

(SEC-05 in [`.planning/REQUIREMENTS.md`](.planning/REQUIREMENTS.md).)

## Run from source

**Requirements:**
- macOS 14 Sonoma or newer
- Xcode 27.0 or newer (older Xcode builds, but the popover background is opaque instead of translucent)
- An OpenRouter API key — https://openrouter.ai/keys (read-only is sufficient) — and/or signed-in `claude`, `codex` CLIs; and/or a running local LLM runtime (Ollama / LM Studio / llama.cpp)

**Steps:**

1. Open `AgentsUsageBar.xcodeproj` in Xcode.
2. Set the `OPENROUTER_API_KEY` environment variable for the scheme:
   Product → Scheme → Edit Scheme → Run → Arguments → Environment Variables → add `OPENROUTER_API_KEY = <your-openrouter-key>`
3. Press ⌘R to build and run. The gauge icon appears in the menu bar.
4. Click the icon. The popover shows one row per detected provider — USD spent today, tokens, balance, quota bar, and reset time.

If `OPENROUTER_API_KEY` is not set, the app still launches and shows an "OpenRouter — not configured" placeholder row.

**Quit:** Click "Quit Agents Usage Bar" in the popover footer, or press ⌘Q with the popover focused.

## Configuration (optional)

Place a `config.toml` file at `~/.config/agents-usage-bar/config.toml`:

```toml
refresh_interval = "5m"   # 1m, 2m, 5m, 15m, 30m, or manual
threshold = 0.80           # 0.0–1.0 — quota fraction that triggers a warning notification

[openrouter]
api_key   = "<your-openrouter-key>"  # overridden by OPENROUTER_API_KEY env var
# management_key = "<your-management-key>"  # optional; rebuilds the last 30 UTC days of history. Overridden by OPENROUTER_MANAGEMENT_KEY

[budgets]
# Optional monthly spend caps in USD; warn at the threshold and at 100%. Settings values win.
# `aub stats` ends with this month's spend against each budget.
# Subscription usage (Claude Pro/Max, ChatGPT plans) is never spend.
# total_usd      = 50
# claude_usd     = 20
# codex_usd      = 20
# openrouter_usd = 10

[ollama]
# Ollama Cloud usage row — on automatically after `ollama signin` or with a key.
# api_key     = "<your-ollama-key>"  # overridden by OLLAMA_API_KEY env var
# billing_day = 15                   # day of month your included usage resets (shows a countdown)
# cloud       = false                # hide the Ollama Cloud row

[llamacpp]
port = 8080                          # Homebrew / vanilla llama-server only

# Built-in: LM Studio's bundled llama-server (not the Express app server on 1234).
# Matched by binary path under ~/.lmstudio/extensions/backends/
# [engine.lms-llamacpp]
# enabled = true
# port = 8123                        # optional fallback if process discovery misses

# Add more llama.cpp-compatible engines:
# [engine.classifier]
# name = "Local classifier"
# kind = "llamacpp"
# port = 8123
# # or: match_path = "/path/fragment/in/the/binary"
```

Environment variables take precedence over `config.toml` values (env > toml > defaults).

## Command line (`aub`)

The app binary is also the `aub` CLI. Install it from **Settings → General → Command Line**. The default destination is `~/.local/bin` (XDG user executables; no admin prompt). The picker also offers `/opt/homebrew/bin` and `/usr/local/bin` — the latter is on stock macOS PATH via `path_helper`, but usually needs administrator access.

If you install to `~/.local/bin`, add it to PATH:

```
fish_add_path ~/.local/bin
# zsh/bash: export PATH="$HOME/.local/bin:$PATH"
```

Or symlink yourself:

```
ln -sf "/Applications/AgentsUsageBar.app/Contents/MacOS/AgentsUsageBar" ~/.local/bin/aub
```

```
aub                         # menu-bar cache (same layout as the popover; fast); live when the cache has no rows
aub --live                  # fetch providers now
aub usage --json            # cached snapshot, machine-readable
aub quota claude            # limits + reset windows (cache)
aub dashboard [provider]    # open the dashboard window (agentsusagebar://dashboard)
aub settings                # list keys
aub settings get threshold
aub settings set threshold 0.70
aub usage --cached          # read only the cache, even when it has no rows
```

Settings writes go to the same `aub.*` UserDefaults keys as the GUI. API keys are still env / `config.toml` only.

### CLI themes

Run `aub themes` to see the active theme. The default is `compact`. Use `--theme` to try a different look for one command.

![Prism and Arcade showing the same sample usage report](docs/cli-themes.png)

![Lunar, Deck and Bonsai showing the same sample usage report](docs/cli-landscapes.png)

```sh
aub --theme prism
aub quota --theme arcade
AUB_ANIMATE=1 aub --theme lunar
aub quota --theme deck
aub settings set cli-theme bonsai
```

`--theme` overrides `AUB_THEME`, which overrides the saved `cli-theme` setting. Set it back with `aub settings set cli-theme compact`.

Prism, Arcade, Lunar, Deck, and Bonsai use 256 colors. Set `AUB_ANIMATE=1` to play a short intro in a color terminal. Use `--no-color` or `NO_COLOR` to turn off both color and motion. Piped output and JSON skip the intro.

### Antigravity quota

Install the [Antigravity CLI](https://antigravity.google/) and sign in with `agy`. Restart AUB after signing in. The menu bar and `aub` show model-group quota and reset times. `aub` also adds today's tokens from each conversation transcript (`input_tokens` + `output_tokens` + `cache_read_tokens` on planner responses). Antigravity does not report spend. To fetch now, run `aub quota antigravity --live`.

AUB runs `agy` to fetch quota. Antigravity handles its own sign-in and talks to Google directly. AUB does not read the Antigravity token.

### Install the CLI without the app

The Go build of `aub` needs no app and no Swift. It runs on Linux and macOS, on `amd64` and `arm64`.

To install the latest release into `~/.local/bin`, run the install script:

```
curl -fsSL https://raw.githubusercontent.com/noomz/agents_usage_bar/main/scripts/install.sh | sh
```

The script checks the tarball's SHA-256 against the release's `aub-checksums.txt`, needs no `sudo`, and changes no shell config. It prints a PATH hint when the directory is not on PATH. Set `AUB_INSTALL_DIR` to pick another directory, or `AUB_VERSION=v0.1.28` to pick a release.

To install by hand, download `aub-<os>-<arch>.tar.gz` and `aub-checksums.txt` from the [GitHub Releases page](https://github.com/noomz/agents_usage_bar/releases), check the checksum, and put `aub` on your PATH.

To build from source with Go, run:

```
go install github.com/noomz/agents_usage_bar/cli/cmd/aub@latest
```

`go install` finds versions through `cli/vX.Y.Z` tags, which the release workflow pushes.

The darwin tarballs are not notarized. If macOS blocks a binary from a tarball that you downloaded with a browser, run `xattr -d com.apple.quarantine aub`.

These commands work on a standalone install:

- `aub`, `aub usage`, and `aub quota` fetch live while the cache has no provider rows. With `--cached`, they read only the cache and print a hint when it is empty.
- `aub settings` stores its values in `~/.config/agents-usage-bar/settings.json` on Linux, and under `$XDG_CONFIG_HOME` when that is set. On macOS it uses the app's UserDefaults keys.
- `aub themes` works the same on every platform.
- `aub hook install` reports Claude quota and cost per ccs account, not only the `~/.claude` account. It wires a status line tee into `~/.claude/settings.json` and each `~/.ccs/instances/*/settings.json`, keeps any existing status line running through it, and sets `claude-source=hook`. `aub hook uninstall` restores the status lines and sets `claude-source=sessionReads`. `aub hook` prints each target's state and each account's feed age. It changes nothing.

  The hook has these limits:

  - Quota updates only while a Claude Code session runs, because Claude Code sends the data only when it updates the status line.
  - Data older than 24 hours is stale. The row then shows no quota and zero cost.
  - No history exists from before the install.

These commands differ on a standalone install:

- `aub stats` stays empty, and `aub --cached` keeps printing its hint, because only the app writes provider rows and daily history. A later poll mode will write them.
- `aub dashboard` needs the macOS app.

`aub` never refreshes an OAuth token, on any platform. It reads `~/.claude/.credentials.json` and the other CLI login files and never writes them. An access token is used until its stated expiry. After that, the Claude row shows local tokens and cost with no quota bars until Claude Code refreshes the login.

### Usage history export

The app keeps one file per day for the last 90 days. `aub stats` reads it; `--json` and `--csv` export it to stdout.

```
aub stats --json > history.json        # every retained day
aub stats --csv --days 30              # one row per provider per day
aub stats --csv quota --provider claude
aub stats --csv events --since 2026-10-01 --until 2026-10-14
```

The default range is every retained day, today included. `--days N`, `--since DATE`, `--until DATE` (inclusive, `yyyy-MM-dd`), and `--provider ID` narrow it.

**JSON** is `{schemaVersion: 1, exportedAt, range: {from, to}, days: [...]}`. Each day has `date`, `timeZone`, `sealed` (`false` for today, which is still open), `records`, `events`, and `gaps` (enabled providers seen in the range with no record that day). Unknown values are `null`, never `0`. Money is a decimal string.

**CSV** writes one table per run. A gap is a missing row, an unknown value is an empty cell, and money is a plain number.

| `--csv` | One row per | Columns |
|---|---|---|
| (default) | provider per day | date, provider, tokens, costUSD, valueUSD, costEstimated, balanceUSD, billingModel, origin, sealed, firstSeen, lastSeen |
| `accounts` | account per provider per day | date, provider, account, label, billingModel, plan |
| `events` | usage event | date, time, provider, kind, window, account, fraction, notified, carriedOver |
| `quota` | quota window per provider (and account) per day | date, provider, account, window, peak, peakResetsAt, endOfDay |

`costUSD` is spend from metered accounts. `valueUSD` is the API-equivalent value of subscription accounts (tokens times list price); it is not money you paid and is never added to spend. `costEstimated` is `true` when cost is tokens times the bundled price table. `billingModel` is `metered`, `subscription`, `local`, or `mixed`. `origin` is `observed` (polled that day) or `backfilled` (rebuilt later).

Each table's columns are fixed for `schemaVersion` 1. New columns are only appended; a rename or removal bumps the version.

> **Privacy:** exports can contain ccs instance names and plan names. They never contain emails, raw account ids, or tokens. Check an export before you share it.

## Build for distribution

Releases are produced by the GitHub Actions release workflow (`.github/workflows/release.yml`) on `v*` tag push: archive → sign with Developer ID → export → DMG via `create-dmg/create-dmg` → notarize via `xcrun notarytool` → staple → EdDSA-sign for Sparkle → publish to GitHub Releases + update appcast on `gh-pages`. The one-time credential provisioning (Apple Developer ID `.p12`, App Store Connect API `.p8`, Sparkle EdDSA key pair, etc.) is documented in [`docs/release-setup.md`](docs/release-setup.md).

For ad-hoc local builds (unsigned):

```bash
xcodebuild build \
  -project AgentsUsageBar.xcodeproj \
  -scheme AgentsUsageBar \
  -configuration Release \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO
```

## Security

To report a vulnerability **privately**, see [`SECURITY.md`](SECURITY.md). Do not file public issues for security reports.

## License

Released under the [MIT License](LICENSE). Copyright (c) 2026 lazym0m3nt@gmail.com.
