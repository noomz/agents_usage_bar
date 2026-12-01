# SPEC — Fleet sync

Prior spec archived: `docs/specs/usage-history.md`.

Source: design `.scratch/fleet-sync/PLAN.md`, approved by review on 2026-12-01 after 7 rounds, with the reviews and measurements beside it (detail lives there; this spec is the contract). The design folder is local only: it names real machines and holds measured counts, so it is never committed (C3).

Fleet sync lets a few machines of one owner show each other's AI usage. Each member publishes one small snapshot over the tailnet and pulls the others. There is no leader and no shared log. Phase 1 promises:

1. Each host's own rows, shown per host and never merged.
2. A shared Claude peak (highest reading seen), labelled "inferred", only for config roots the owner declares dedicated to one account.
3. A Claude subtotal, "cost of quiet checkpointed sessions started today". It is not today's spend and not a bill.

It does not promise which account answered a request or who paid for it; the host cannot verify either. An unresolved payer stays "unknown". The API-key cost line is off until its own gate passes.

## §G

G1|Show every member's usage rows, an inferred shared Claude peak, and a Claude subtotal on any member, with no new provider call and no change to standalone AUB.

## §C

C1|Fleet mode is opt-in and off by default. Standalone AUB is unchanged when it is off.
C2|This file is the contract. Implementation waits until the user invokes build.
C3|This repo is public. Specs, tests, fixtures and commits contain no real host name, tailnet name, account, org or session ID, email, path under a real home, spend, or measured count. Fixtures are synthetic.
C4|No new provider call on macOS: the app stays the only poller. Phase 1 changes nothing in the app, the engine cache, the statusline tee or the installers. Fleet code lives in the Go CLI, `cli/internal/fleet`, with no new third-party dependency.
C5|One owner's machines only. All members hold one shared key, so a member is trusted not to lie.
C6|Work ships in slices S0–S4 in §T order. Each slice is releasable on its own. Shared peaks (S4) ship last and stay off until their gate passes.
C7|A slice is done when CI Build-and-test is green on its PR and the slice's gate passes on real members. The gate result (pass or fail per criterion, sample counts, no identifiers) is posted on the slice issue; raw logs stay in the design folder.
C8|One GitHub issue per slice. Build PRs close their slice's issue. A reviewer reads the whole branch diff before merge.
C9|A gate with too few samples or only inconclusive trials counts as failed. Each gate names what a failure turns off.

## §I

I1|Transcripts|Roots `~/.claude/projects`, `~/.ccs/instances/*/projects`, `~/.ccs/shared/context-groups/*/projects`. Records read: `session-owner` (`accountUuid`, `organizationUuid`, `sessionId`, optional `via`; no timestamp), `cost-state` (`sessionId`, `totalCostUSD`, `startTime` int ms, `modelUsage.<model>.costUSD`, `hasUnknownModelCost`; no timestamp, no end time), the first record `timestamp`, and from `assistant` records only `isApiErrorMessage`, `message.usage.output_tokens`, `quotaLimits`. These are Claude Code internals and can change.
I2|Statusline feed|`claude-hook/sessions/` payload files, pruned after 48 h (`cli/internal/providers/claude/hookinstall.go`, `cli/internal/providers/claude/hook.go`). Payload has `session_id`, `transcript_path`, `cost.total_cost_usd`, `rate_limits` (`five_hour`, `seven_day`: `used_percentage`, `resets_at` epoch s). No account.
I3|Root config|A root's `.claude.json` `oauthAccount`: `accountUuid`, `organizationUuid`, `organizationType`, `hasExtraUsageEnabled`. Read-only. `ClaudeAccountPlans.swift` falls back to metered on a read failure; fleet code never uses it.
I4|Host rows|macOS: the app's `today.json` (`Infrastructure/FileCacheStore.swift`), decoded by `cli/internal/cache`. Linux: `aub fleet fetch` runs the existing one-shot fetch (`cli/internal/cli/session.go`) and writes `fleet/rows.json`.
I5|Fleet dir|`<data>/fleet/` under the data dir from `cli/internal/paths/paths.go`, mode 0700, files 0600: config, key and key epoch, `roots.json` (declarations), `rows.json`, `readings.json`, scanner offsets, `peers/`, `sent/<digest>.json` (8 days).
I6|CLI|New `aub fleet` subcommands: `init`, `join`, `peer add|remove`, `rekey`, `serve`, `fetch`, `view [--at T] [--json]`, `declare <root> --dedicated [--subscription-only|--key-only]`.
I7|Host doc|Canonical JSON. Header `schema`, `fleet_id`, `key_epoch`, `host_id`, `generated_at`, `poll_interval_s`, `cache`. Row types: `spend`, `period_spend`, `balance`, `credit`, `cap`, `window`, `status` (host rows, each with `as_of`); `claude_scan` (`day{start,end}`, `scanned_at`, `complete`, `reasons[]`, `incomplete_n`, `open_n`, `open_micro`, `carry_n`, `carry_micro`); `claude_session` (`fp`, `class`, `micro`, `ckpt_by`); `claude_reading` (`scope`, `kind`, `resets_at`, `used_bp`, `seen_at`).
I8|Transport|Tailnet-only listener and puller in `serve`, every 60 s. Peers allowlisted by source IP plus an HMAC header with the shared key.

## §V

### Scope and privacy

V1|With fleet mode off there is no listener, no puller, no fleet file I/O and no peer traffic.
V2|A doc carries only I7 fields. No names, paths, emails, prompts, transcripts, credentials, error text, or account, org or session IDs. Rows use a provider enum, a host-local slot number and a window kind from a fixed table; a cached row or window name is never copied.
V3|A session is published only as `fp = HMAC(key, "sess:" ‖ sessionId)` cut to 12 chars. An account is published only as `scope = base32(HMAC(key, "claude:" ‖ accountUuid ‖ organizationUuid))` cut to 16 chars.
V4|`serve` never calls a provider and writes only under `<data>/fleet/`.
V5|Host rows are display only. They are shown per host and never merged or summed across hosts.

### Scanner

V6|A transcript is one `(device, inode)`, read forward from a saved offset. When a file is shorter than its offset, the scanner discards that inode's offset and every value derived from it, and rescans the file before the next publish.
V7|A billed response has `message.usage.output_tokens` above 0 and is not an API error. Every transcript with a billed response or a `cost-state` above 0 is enumerated and gets exactly one state.
V8|Cost check: `startTime` is integer ms, costs are non-negative, `hasUnknownModelCost` is false, and `totalCostUSD` equals the `modelUsage` sum to 1 micro-USD. Owner check: at least one `session-owner`, both IDs are UUIDs, one pair, no `via`. A failed check makes the session `incomplete` (subtotal) or host-only (peak), never a guessed value.
V9|The scan is incomplete when a root cannot be listed, a file cannot be read to its end, or a feed `transcript_path` lies outside the roots.

### Shared Claude peak

V10|Only a root declared `--dedicated` can share. `declare` prints the operating rules (one account only; no token by environment or key helper; no login change while a process runs), requires the owner to confirm every process in the root is stopped, and stores the time and the root's current pair. An undeclared root publishes nothing.
V11|A reading is host-only when any of these holds: the payload `transcript_path` does not resolve inside the declared root by whole path components, is also reachable under another root, or its stem differs from `session_id`; the transcript fails the owner check or its pair differs from the declared pair; its first `timestamp` is missing or earlier than the declaration; the host holds two future `resets_at` values for one `(pair, kind)`. A rejection record counts only while its `resetsAt` is in the future.
V12|When the root's config pair differs from the declared pair or cannot be read, the declaration is revoked and every reading of the root is withdrawn until the owner declares again.
V13|A reading is published one scan after it was first seen if no veto holds. A session that later hits a veto has every reading withdrawn at the next publish.
V14|`readings.json` keeps each session's highest `used_bp` per `(kind, resets_at)` until that reset passes. A reading needs `resets_at` − window length − 10 min ≤ `seen_at` < `resets_at`. It is always shown as "highest seen, inferred".

### Claude subtotal

V15|Each `sessionId` contributes once: its last `totalCostUSD`, read as a decimal and rounded half-even to integer micro-USD, once. All sums are integer.
V16|Every enumerated file is exactly one state. `quiet`: passes the cost check, one `startTime`, cost never falls, no billed response after the last `cost-state`, unchanged for 15 min, and no feed payload for the session that is newer than `ckpt_by` or shows a cost above the checkpoint by more than 1 micro-USD. `open`: the same but changed in the last 15 min or with such a payload; shown, never summed. `incomplete`: anything else; never summed.
V17|`ckpt_by` is the file's modification time at the scan that first read the last checkpoint. It is an upper bound on the checkpoint time and is shown as one.
V18|The fleet day is one `[start, end)` pair of UTC instants, the same on every member. A `quiet` session counts whole in the day containing its `startTime`. A session that started earlier and changed today is carry-over: reported, never summed.
V19|Payer class is `unknown` by default. `subscription` needs a root declared `--dedicated --subscription-only`, a session that passes every V11 veto of that root, `organizationType` `claude_*` and `hasExtraUsageEnabled` false in every scan, and no rejection record with `isUsingOverage` true. `metered` needs the transcript to lie under a root declared `--key-only` and under no other root, by whole path components, and no OAuth evidence (a `session-owner` record in the transcript, or `oauthAccount` in the root config in any scan during the session). OAuth evidence withholds API-key attribution; it does not prove which credential paid. A root has one billing mode at a time, stored with effective times; a session takes a class only when one mode covers it from start to `ckpt_by`. A declaration never applies to an earlier session. Both classes are labelled "inferred".
V20|The `metered` line ("inferred API-key cost of quiet sessions started today") is off until its gate passes. While off, its sessions count as `unknown`. The subtotal ships without it.
V21|A `sessionId` in two inodes on one host is published once as class `copy` with no amount. An `fp` seen more than once in the fleet, or with class `copy`, adds nothing anywhere and makes the view "partial".

### Docs, merge and view

V22|A doc is canonical JSON: sorted keys, integers only. A doc with a missing field, an unknown enum value or more than 65,536 bytes is rejected whole. A member with Claude always publishes a `claude_scan` row, even with no sessions. Its `complete` is true only when every root was listed, every main transcript changed since `day.start` was read to its end, and no canary fired (V9). More than 400 session rows sets `complete` false.
V23|Merged state is one doc per member: the greatest by `(generated_at, sha256(canonical bytes))`. The view is a pure function of state, members, clock and day. `view --at T --json` prints canonical bytes; the same inputs give byte-equal output on every member.
V24|A shared peak per `(scope, kind)` is the greatest live reading by `(used_bp, −seen_at, host_id, doc digest)`. Two live `resets_at` values for one `(scope, kind)` show "conflict" and no peak.
V25|A member passes when its `claude_scan` day equals the view's day at both ends and is at most 180 s old. The subtotal is "complete" only when every Claude member passes with `complete` true, zero `incomplete_n` and `open_n`, and no excluded `fp`. Otherwise it is "partial" with each host and reason. A missing host is never zero. An unknown payer is a line, not a reason for "partial".

V26|The view prints the subtotal as the sum of its lines: subscription value (inferred), inferred API-key cost of quiet sessions started today (only when enabled), and unknown payer. Open sessions and carry-over print beside it, never inside it.

### Transport and time

V27|The listener binds only to the tailnet IP and serves only a request from the configured IP of the `host_id` it claims. A request carries `requester`, a fresh 16-byte `nonce`, `have` (cached doc digest or empty) and an HMAC over those plus `"req"`, `fleet_id`, `key_epoch` and `responder`; failure is 403. Every 200 and 304 carries `served_at` and an HMAC over `"res"`, the request fields, the status, the doc digest and `served_at`.
V28|The puller keeps a nonce for 10 s and deletes it before processing the first matching response; a later response with that nonce is dropped. A 304 is accepted only if its digest equals `have` and the SHA-256 of the cached bytes, read again; otherwise the puller refetches with `have` empty. A replayed read-only request is accepted: it changes no listener state and its reply is bound to a nonce only the first puller holds. The listener allows at most 2 requests per second per peer.
V29|Key, member list and epoch switch together: `current` names epoch `n` and is replaced by one rename, and each loop turn or request loads it once. `rekey` writes epoch `n+1` without a removed host; until every member answers on `n+1`, the view reads "revocation pending".
V30|Skew is `served_at` minus the request midpoint. Over 120 s, the response is quarantined and the host shows "clock skew". A row with `as_of` later than `generated_at` rejects the doc. A doc or row older than 2 × `poll_interval_s` + 60 s is stale. `serve.beat`, touched each pull loop, older than 3 pull intervals reads "sync not running".

## §T

id|status|task|cites
T1|.|S0: Decide and record in the design folder: listen port, how `serve` starts on macOS and on Linux, and which member holds which credential.|C4,C5,I6,I8
T2|.|S1: `cli/internal/fleet`: config, shared key and epoch, `<data>/fleet/` modes, doc types, canonical encoding and whole-doc validation. Golden tests on synthetic docs.|V2,V3,V22,I5,I7
T3|.|S1: Host rows: decode `today.json` on macOS; `aub fleet fetch` on Linux writes `rows.json`. Map names to slots and kinds.|V2,V4,V5,I4
T4|.|S1: Transport and membership: `init`, `join`, `peer add|remove`, `rekey`, listener, puller, challenge, 304, epoch pointer, clock skew and staleness. Fleet off means none of it runs.|V1,V27,V28,V29,V30,I6,I8
T5|.|S1: Merge and `view [--at] [--json]` for host rows. Order test: shuffled and duplicated docs give byte-equal output.|V5,V23,V30
T6|.|S1 gate: three members on one machine 10 of 10 (transport cases, rekey barrier, `serve` under a sandbox allowing only its port, peers, inputs and `fleet/`); trust cases (non-member 403, bad HMAC, foreign rows) and an identifier scan of docs and logs with a planted-slug control; then a 7-day two-member pilot, sampled hourly, where every held doc equals a `sent/` record byte for byte, at least 150 samples.|C7,C9,V1,V2,V4,V27,V28,V29
T7|.|S2: Scanner: roots, inode offsets, shrink rescan, enumeration, cost check, canary, `claude_scan` row.|V6,V7,V8,V9,V22,I1,I2
T8|.|S2 gate 0: on every member, at least 95 of the 100 newest enumerated files older than 1 h pass the cost check; 20 logged sessions turn `quiet` within 20 min of exit with checkpoint equal to the last payload cost and `ckpt_by` within 120 s; 3 killed and 3 resumed sessions read `incomplete` or `open`; 3 sessions idle for 30 min, then continued, leave `quiet` within one scan of the next response.|C9,V8,V16,V17
T9|.|S2: Subtotal: states, contributions, fleet day, carry-over, copies; every payer `unknown`. `claude_session` rows. View amounts, lines, "complete" and "partial".|V15,V16,V17,V18,V21,V25,V26
T10|.|S2 gate: offline fixtures (each `incomplete` cause, `open`, truncation, second path to one inode, renamed copy on a second root and host: $10 counted, $1 excluded, "partial"; each coverage case); pilot on 5 sampled days where the view's sum equals the `sent/` session rows.|C7,C9,V16,V21,V25
T11|.|S3: `declare --subscription-only` and `--key-only` with effective times, payer classes, OAuth-evidence veto. `metered` line stays off.|V19,V20,I3,I6
T12|.|S3 gate: offline payer fixtures (undeclared root, extra usage on in one scan, session older than declaration, key-only with OAuth evidence, session spanning a mode change: all `unknown`). Enabling `metered` needs 3 full days where the key-only root's sum equals the console charge for that key over the same `[start, end)` to 1 cent, each at least $0.50. Passing does not make the line a day's charge: a session counts whole in its start day.|C9,V18,V19,V20
T13|.|S4: `declare --dedicated`, vetoes, publish delay, withdrawal, revocation, `readings.json`, shared peak and "conflict" in the view.|V10,V11,V12,V13,V14,V24
T14|.|S4 gate 0: owner schema on each dedicated root; account-switch trials with an oracle outside the scanner (trial log plus both accounts' usage pages at each candidate render). A clean session publishes a reading within 3 scans, 5 of 5. In-session login, re-login while running, and cross-root resume each need 3 conclusive trials in at most 6 attempts of 30 min, with and without a reference session; a trial is conclusive only with a render matching B alone; one wrong publication fails, even if withdrawn. Rule-break cases run once and their result goes into `declare`'s text. Shared peaks stay off until this passes.|C6,C9,V10,V11,V12,V13
T15|.|S4 gate: offline peak fixtures (each veto alone, sibling prefix, shared path, revoke, two live windows, expired rejection, coincident windows, clean publish); pilot with at least 20 samples where both members' `view --at T --json` agree byte for byte and each peak is the maximum over both `sent/` tables.|C7,C9,V11,V14,V23,V24

## §B

id|date|cause|fix
