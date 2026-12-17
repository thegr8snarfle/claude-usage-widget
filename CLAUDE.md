# CLAUDE.md

Guidance for Claude Code when working in this repository.

## Project overview

`claude-usage-widget` is a native **macOS menu-bar app** that shows a live, running
visualization of your Claude Code usage. Its centerpiece is your **current session usage
and time-until-reset** — the same numbers `/usage` shows — with a token/cost breakdown
underneath. It refreshes on a timer so everything stays current while you work.

The app is a menu-bar utility (no Dock icon, no main window): a `MenuBarExtra` whose label
is a glanceable readout and whose popover holds the full detail view.

### What it shows

- **Session gauge (the hero)** — a ring showing the current 5-hour session %, a live
  countdown to reset, the reset wall-clock time, and the cap. Colored by the plan's own
  severity (normal / warning / critical). Rendered **only when the account reports a
  session window** (`SessionUsageSnapshot.supportsSessionWindow`, decided by the reader
  from the source data) — never gate this on a hardcoded plan-name list.
- **Plan chip** — the signed-in plan from `oauthAccount.organizationType`. With no
  subscription behind the CLI (signed out, login expired, or API/console billing, which has no sliding
  windows) the gauge, weekly rows, and alerts are hidden in favor of an explanatory card.
- **Menu-bar readout** — session `%` + short time-to-reset (e.g. `89% · 2h`); falls back
  to today's estimated cost when no session is cached.
- **Weekly windows** — any weekly limits the plan reports, shown only when present.
- **Usage by product** — `WeeklyBreakdown`, from `utilization.seven_day_breakdown`: each
  product's share of the week's usage, under the all-models bar. Anthropic's figures for the
  whole plan, so **never combine them with the local log estimates**, which cover only
  Claude Code on this Mac. The field is undocumented: it's decoded through `Lenient` so a
  changed shape can't blank the gauges, and rows use the names Anthropic sends (there is no
  Duet row as of Dec 2026; don't infer one). There is no split for the session window.
- **Burn-rate forecast** — where the current window lands at the average rate so far
  (`OverageForecast`, a pure function). Returns nil in the first 15 minutes of a window;
  early extrapolation is unstable and a confidently wrong number is worse than none.
- **Extra usage** — authoritative pay-as-you-go spend from `utilization.extra_usage` +
  `utilization.spend`. Hidden unless the account has ever enabled it.
- **Claude Code on this Mac (secondary)** — stat tiles, a cost chart, and a per-model breakdown,
  all estimated from local logs, over a selectable `UsagePeriod` (session/day/week/month).

### Where the data comes from

Two independent **local** sources — no network calls, no auth, no API access:

1. **Session & weekly limits** — read from `~/.claude.json` →
   `cachedUsageUtilization.utilization`. This is Claude Code's *own cache* of the `/usage`
   response (session percent, `resets_at`, severity, dollar caps). Because `resets_at` is
   absolute, the reset countdown stays accurate even if the cache is briefly stale;
   `fetchedAtMs` surfaces the cache age. Mapping lives in `SessionUsageReader.swift`.

   `SessionUsageService` watches the file with a `DispatchSource` vnode source (re-armed
   across Claude Code's atomic replaces) with a 60s safety timer. The cache only refreshes
   when something asks the CLI for usage, and the key can be missing entirely (e.g. right
   after `/login`), so the file-watch alone leaves the gauge looking frozen.

   The live session number comes from an **active probe** (`UsageProbe` +
   `SessionUsageService.runProbe`): the widget runs `claude -p "/usage"` every ~7 min while
   a session is active (and always on popover open / Refresh) and parses
   `Current session: NN% used · … · resets …`. Current CLIs also write the result to the
   cache, so **whichever of probe and cache is newer wins** (`SessionUsageService.merge`).
   **This is zero token cost** — no billable model turn. Key constraints to preserve:
   - **Gate the timer on an active session.** `UsageProbe.sessionActive()` reads the CLI's
     session registry (`~/.claude/sessions/*.json`: live pid, and not idle or idle < 10 min).
     It's undocumented, so a `ps` check is the fallback. A TTY alone proves nothing: IDE
     sessions have none, and `bg-spare` helpers do. Popover open and Refresh skip the gate,
     because claude.ai and the desktop app spend the same plan while the CLI is idle.
   - **Signed out looks like success.** `claude -p "/usage"` exits 0 with no session line,
     and `oauthAccount` outlives an expired login. So when nothing parses, the probe asks
     `claude auth status`; `loggedIn: false` sets `signedOut`, which overrides the cached
     profile until a probe succeeds. Never infer "signed in" from `oauthAccount` alone.
   - **Never leave transcript clutter.** Probes pass `--no-session-persistence`, with a fixed
     working dir and `purgeProbeTranscripts` as a backstop.
   - **Never poll Anthropic's API directly on a clock.** The only outbound calls go through
     the local `claude` CLI.

   Between probes the value holds and the UI marks it "as of &lt;time&gt;" / dims the stale %
   rather than implying it's live.
2. **Token & cost** — parsed from `~/.claude/projects/**/*.jsonl`. Assistant responses
   carry a `usage` block; events are de-duplicated (by message + request id so resumed
   sessions aren't double-counted), rolled up by day and model, and priced with a local
   table (`Pricing.swift`). Costs are **estimates**.

## Tech stack

- **Swift 6** (strict concurrency), built as a **Swift Package** executable — no Xcode
  project required. Opening the package in Xcode works too.
- **SwiftUI** `MenuBarExtra` (`.menuBarExtraStyle(.window)`) + **Swift Charts**.
- **AppKit** only where needed: `NSApplicationDelegateAdaptor` sets
  `.setActivationPolicy(.accessory)` to hide the Dock icon.
- **CoreGraphics** for the app-icon generator (`scripts/make-icon.swift`).
- Targets **macOS 14+**.

## Commands

- `swift build` — debug build
- `swift test` — unit tests for the probe, activity check, merging, and pricing
- `swift run ClaudeUsageWidget` — run in the foreground (quit from the menu)
- `swift run ClaudeUsageWidget --dump` — headless: print session limits + local rollup and
  exit (no UI). Use this to verify parsers without launching the menu-bar app.
- `./scripts/bundle-app.sh` — release build wrapped in `dist/ClaudeUsageWidget.app`
  (menu-bar only, with icon). See README for install / login-item steps.
- `./scripts/make-icon.sh` — regenerate `assets/AppIcon.icns` from the CoreGraphics
  generator.

## Architecture

Keep the three concerns separate:

- **Reading/parsing** (pure, `Sendable`, off the main actor): `LogParser`,
  `SessionUsageReader`, `DateUtil`, `Pricing`.
- **State** (`@MainActor` `ObservableObject`s that publish snapshots): `UsageStore`
  (token logs, on a 15s timer), `SessionUsageService` (session cache, file-watched via
  `DispatchSource` + 60s safety timer).
- **Views** (presentational SwiftUI): `ContentView`, `MenuBarLabel`, `Theme` (`RingGauge`,
  `WindowRow`, `ProductBreakdown`), plus formatting in `Formatters`.

Value/model types live in `Models.swift` and `SessionUsage.swift`. `DumpMode` powers
`--dump`. See the README's layout table for the full file list.

## SwiftUI & macOS conventions

### `MenuBarExtra` — the big trap

- **Never put a `TimelineView`, animation, or any continuously-changing content in the
  `MenuBarExtra` *label*.** Doing so makes SwiftUI re-set the status-item image every tick
  → `NSStatusItem._adjustLength` re-layout → re-triggers `MenuBarExtraHost.requestUpdate`
  in a tight loop that **pins the main thread at ~100% CPU** (beachball; Quit stops
  responding; async work can't publish). The label must render the *current* snapshot
  statically and update only when its `ObservableObject` republishes.
- Per-second UI (e.g. the live reset countdown) belongs in the **popover** content, not the
  label. A `TimelineView` there is fine — it only runs while the popover is open.
- Drive periodic refresh from a `Timer` on the service, and let SwiftUI re-render off the
  `@Published` change — not off a view-side ticker in the label.

### Concurrency (Swift 6 strict)

- State objects are `@MainActor final class … : ObservableObject`. Do file IO / parsing in
  `Task.detached(priority: .utility)` and assign results back on the main actor.
- Types passed across actor boundaries must be `Sendable`. Note formatters
  (`ISO8601DateFormatter`, `DateFormatter`) are **not** `Sendable` — construct them inside
  the detached work (see `LogParser.makeDateParser()`), don't hold them as shared state.
- `start()` on the services is **idempotent** (guarded by a `started` flag) so it can be
  called from multiple `.onAppear`s (menu-bar label at launch + popover on open) without
  stacking timers. Kick data loading at launch, not only when the popover first opens.

### Components & style

- **Functional/declarative SwiftUI only.** Small, composable views; prefer `private`
  computed-property view sections over one giant `body`.
- Prefer **value types** (`struct`, `enum`) for models; keep them `Sendable`.
- Keep business logic (parsing, pricing, severity) **out of views** so it's unit-testable
  and reusable by `--dump`.
- Watch **CSS-style selector collisions' Swift equivalent**: don't let a general modifier on
  a container silently fight a specific one on a child. Be explicit with spacing/padding.
- Reference the plan's own **severity** (`UsageSeverity`) for color, never hard-code
  green/orange/red at call sites — go through `severity.color` in `Theme.swift`.

### Robustness notes

- Claude Code's cache timestamps use microsecond precision + explicit offsets
  (`…640741+00:00`), which `ISO8601DateFormatter` rejects. `DateUtil.parseISO` strips and
  retries — reuse it, don't add another ad-hoc parser.
- Because `resets_at` is absolute, always derive countdowns from it against `now`; never
  assume the cache is fresh.

## Cost / pricing

**Two different kinds of dollars, never to be blended:** `utilization.spend` /
`extra_usage` are **authoritative** figures from Anthropic (spend is in *minor* units with
an `exponent` — divide, don't assume cents), while everything derived from local logs is an
**estimate**. Keep them in separate UI elements and label the estimates as such. The same
rule applies to the burn-rate forecast, which is an extrapolation, not a reported number.

Prices live in `Pricing.swift` (USD per 1M tokens), matched by **model family and version**;
an unlisted version uses the family's newest listed rate, so add new models when they ship.
Cache-creation tokens use a single "cache write" (5-minute) rate. All dollar figures from logs are estimates;
only the `/usage`-sourced session/weekly numbers are authoritative.

## App icon

The icon *is* the product's signature element: the session ring gauge, its arc sweeping the
severity scale (emerald → amber → coral) on a warm charcoal tile. It's generated from code
(`scripts/make-icon.swift`, CoreGraphics) → `assets/AppIcon.icns` → bundled by
`bundle-app.sh` (`CFBundleIconFile = AppIcon`). Change the icon by editing the generator and
re-running `./scripts/make-icon.sh`, not by hand-editing PNGs.

## Git

Personal local project. Don't `git commit`, `git push`, or create/publish branches unless
explicitly asked — make changes locally and wait for an explicit instruction.
