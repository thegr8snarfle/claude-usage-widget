# Claude Usage Widget

A native **macOS menu-bar app** that shows a live, running visualization of your
Claude Code usage. Its centerpiece is your **current session usage and time until
reset** — the same numbers `/usage` shows — with a token/cost breakdown underneath.
It refreshes on a timer so everything stays current while you work.

Built with SwiftUI (`MenuBarExtra`) + Swift Charts, as a Swift Package — no Xcode
project required.

## What it shows

- **Session gauge (the hero)** — a ring showing your current **5-hour session %**,
  a **live countdown to reset**, the reset wall-clock time, and the cap (dollar
  amount on dollar-metered plans, otherwise the 100% mark). Colored by the plan's
  own severity (normal / warning / critical).
- **Menu-bar readout** — session `%` and short time-to-reset (e.g. `89% · 2h`),
  always visible; falls back to today's estimated cost if no session is cached.
- **Weekly windows** — any weekly limits the plan reports (all-models / Opus / …),
  shown only when present.
- **Local activity (secondary)** — stat tiles (today / 14-day / requests), a daily
  cost chart, and a per-model breakdown, all estimated from local logs.

### Where the data comes from

Two independent local sources, no network calls or auth:

1. **Session & weekly limits** — read from `~/.claude.json` →
   `cachedUsageUtilization.utilization`. This is Claude Code's *own cache* of the
   `/usage` response (session percent, `resets_at`, severity, dollar caps). Because
   `resets_at` is an absolute timestamp, the **reset countdown stays accurate even
   if the cache is briefly stale**; the widget shows how old the cache is.
2. **Token & cost** — parsed from `~/.claude/projects/**/*.jsonl`. Assistant
   responses carry a `usage` block (input / output / cache-creation / cache-read
   tokens); events are de-duplicated (by message + request id, so resumed sessions
   aren't double-counted), rolled up by day and model, and priced with a local table.

## Requirements

- macOS 14+
- Swift 6 toolchain (Xcode 16+ or the Swift toolchain command-line tools)

## Run it

```bash
# Dev run (foreground; quit from the menu):
swift run ClaudeUsageWidget

# Headless sanity check — prints a summary and exits, no UI:
swift run ClaudeUsageWidget --dump

# Build a double-clickable .app (no Dock icon, menu-bar only):
./scripts/bundle-app.sh
open dist/ClaudeUsageWidget.app
```

## Packaging & auto-start at login

**1. Package into a `.app`**

```bash
./scripts/bundle-app.sh
```

This runs `swift build -c release` and wraps the binary in `dist/ClaudeUsageWidget.app`
with an `Info.plist` that sets `LSUIElement=true` (menu-bar only, no Dock icon) and
`LSMinimumSystemVersion=14.0`.

**2. Install to a stable location**

`dist/` is a build-output folder and gets wiped on every rebuild, so a login item must
point at a permanent path — copy the app into `/Applications` (or `~/Applications` if you
lack permission):

```bash
cp -R dist/ClaudeUsageWidget.app /Applications/
open /Applications/ClaudeUsageWidget.app
```

**3. Register it as a login item**

```bash
osascript -e 'tell application "System Events" to make login item at end \
  with properties {path:"/Applications/ClaudeUsageWidget.app", hidden:true}'
```

`hidden:true` starts it silently at login — just the menu-bar icon, no window flash.
It now appears in **System Settings → General → Login Items** ("Open at Login"), where you
can also toggle or remove it. To remove it from the command line:

```bash
osascript -e 'tell application "System Events" to delete login item "ClaudeUsageWidget"'
```

**Updating after a code change:** quit the running copy (menu → Quit, or
`pkill -f Applications/ClaudeUsageWidget`), then re-run `./scripts/bundle-app.sh` and
`cp -R dist/ClaudeUsageWidget.app /Applications/`. The path is unchanged, so the login
item keeps working.

> **Note:** the bundle is unsigned (`dev.local.claude-usage-widget`). That's fine for
> personal use since it's built locally (no Gatekeeper quarantine flag), but it will
> prompt if zipped and moved to another Mac.

## Cost estimates

Costs are **estimates**. Prices live in `Sources/ClaudeUsageWidget/Pricing.swift`
(USD per 1M tokens) and are matched by substring of the model id so version bumps keep
working. Cache-creation tokens are priced at a single "cache write" rate. Edit that
file to keep rates current or to add models.

## Session limits (/usage)

The session gauge reads `~/.claude.json` → `cachedUsageUtilization`. Claude Code
writes this cache itself as you use it, so **the widget shows real `/usage` numbers
without any account/API access**. If you've never run `/usage`, the cache may be
empty until Claude Code populates it — the widget shows a short "run `/usage` once"
prompt in that case.

Fields consumed: `utilization.five_hour` (session percent + `resets_at` + dollar
fields), `utilization.limits[]` (per-window `severity`, `is_active`), the
`seven_day*` weekly buckets, and `fetchedAtMs` (cache age). Mapping lives in
`SessionUsageReader.swift`.

### How it refreshes (and why it's free)

The widget **never fetches usage itself** — it only mirrors Claude Code's cache.
`SessionUsageService` watches `~/.claude.json` with a `DispatchSource` file-watch, so
the gauge updates the moment Claude Code rewrites the cache (re-armed across the
atomic file replaces Claude Code does), with a 60s timer as a safety net.

Claude Code refreshes that cache **as you interact with an active session** — in
practice, each time you submit a prompt. (Verified: the cache updates on prompt
submission, but *not* during long tool-only stretches, and *not* from a headless
`claude -p` run — so there's no point polling it awake; only real interactive use or
`/usage` refreshes it.) That's exactly when you're watching the toolbar, so the gauge
stays current while you work.

When you stop interacting the numbers hold at their last value — which is correct, since
idle time doesn't consume the window — and the UI says so: the popover shows a green
**"Live"** pill when the cache is fresh and **"as of &lt;time&gt;"** once it's older than
~10 min, and the menu-bar % dims when stale so a held number never masquerades as
real-time. This keeps the widget at **zero token cost**: it never calls Anthropic itself.

## Layout

| File | Role |
| --- | --- |
| `SessionUsage.swift` | `UsageWindow` / `SessionUsageSnapshot` / `UsageSeverity` — the `/usage` model |
| `SessionUsageReader.swift` | Decodes `cachedUsageUtilization` from `~/.claude.json` |
| `SessionUsageService.swift` | `ObservableObject` that file-watches the cache (+ 60s safety timer) |
| `LogParser.swift` | Reads/decodes transcripts, de-dups, and aggregates (pure functions) |
| `Models.swift` | Token value types: `UsageEvent`, `DailyUsage`, `UsageTotals`, `ModelUsage` |
| `Pricing.swift` | Editable per-model pricing table + display names |
| `UsageStore.swift` | `ObservableObject` that re-parses the token logs on a timer |
| `ContentView.swift` | Popover UI: session hero, weekly rows, local-activity charts |
| `MenuBarLabel.swift` | The compact menu-bar readout (session % + reset countdown) |
| `Theme.swift` | Severity colors, `RingGauge`, `WindowRow` |
| `Formatters.swift` | Token / USD / countdown / clock formatting |
| `DateUtil.swift` | Tolerant ISO-8601 parsing (millis + microsecond offsets) |
| `DumpMode.swift` | `--dump` headless summary |

## Notes

- The session cache is **file-watched** (`SessionUsageService`, with a 60s safety
  timer); token logs re-parse every 15s over a 14-day window (`UsageStore`). The reset
  countdown ticks every second in the popover via `TimelineView`.
- Reading/parsing runs off the main actor; the code builds clean under Swift 6
  strict concurrency.
