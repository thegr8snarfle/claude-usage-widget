# Claude Usage Widget

<p align="center">
  <img src="./assets/screenshot.png" alt="Claude Usage Widget popover" width="440">
</p>

A native **macOS menu-bar app** that shows a live visualization of your Claude Code
usage. Its centerpiece is your **current session usage and time until reset** — the same
numbers `/usage` shows — with a token/cost breakdown underneath, and optional **desktop
notifications** as you approach a limit.

Built with SwiftUI (`MenuBarExtra`) + Swift Charts, as a Swift Package — no Xcode project
required.

- [What it shows](#what-it-shows)
- [Run it](#run-it)
- [How it works](#how-it-works) ← start here if SwiftUI is new to you
- [How the session number stays live](#how-the-session-number-stays-live-the-usage-probe)
- [Usage alerts (toasts)](#usage-alerts-toasts)
- [Packaging & auto-start at login](#packaging--auto-start-at-login)
- [**Debugging**](#debugging) ← processes, polling, notifications
- [File layout](#file-layout)

## What it shows

- **Session gauge (the hero)** — a ring showing your current **5-hour session %**, a
  **live countdown to reset**, the reset wall-clock time, and the cap (dollar amount on
  dollar-metered plans, otherwise the 100% mark). Colored by the plan's own severity
  (normal / warning / critical). Shown only when the account actually reports a rolling
  session window — accounts that don't (API/console billing) get their weekly windows
  instead of an empty gauge.
- **Menu-bar readout** — a severity-tinted gauge icon + session `%` (e.g. `⏛ 89%`), kept
  deliberately narrow so macOS is less likely to hide it when the menu bar fills up (e.g.
  the screen-recording **Stop** control appearing); falls back to today's estimated cost if
  no session is cached. The reset countdown lives in the popover.
- **Weekly windows** — any weekly limits the plan reports (all-models / Opus / …), shown
  only when present.
- **Usage by product** — under the weekly bar, which Anthropic products that usage came
  from (Claude Code, Chats, Cowork, Other), as reported by Anthropic. Weekly only: there is
  no such split for the 5-hour session. Claude Duet has no row of its own yet; if Anthropic
  adds one, it shows up automatically.
- **Usage alerts** — optional macOS notifications when a window crosses a threshold you
  pick (e.g. 80%, 95%). See [Usage alerts](#usage-alerts-toasts).
- **Burn-rate forecast** — under the gauge, where the current window is heading at the
  present rate ("At this rate, 100% by 7:14pm"). Suppressed in the first 15 minutes of a
  window, where extrapolation is meaningless. Always an **estimate**.
- **Extra usage** — if your account has pay-as-you-go usage beyond the plan enabled, the
  real spend against its limit (authoritative dollars from Anthropic, not local estimates).
  Hidden entirely for accounts that have never used it.
- **Claude Code on this Mac (secondary)** — stat tiles, a cost chart, and a per-model breakdown,
  all estimated from local logs, over a **reporting period you pick** (Session / Today /
  7 days / 30 days). "Session" aligns to the plan's real 5-hour window rather than a
  trailing five hours. The choice persists; the plan gauges above are unaffected.

## Requirements

- macOS 14+
- Swift 6 toolchain (Xcode 16+ or the Swift command-line toolchain)
- The `claude` CLI on your `PATH` (used for the live [`/usage` probe](#how-the-session-number-stays-live-the-usage-probe))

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

> **Notifications need the bundled `.app`.** macOS only delivers notifications from a
> signed app bundle, not a bare `swift run` binary. `bundle-app.sh` ad-hoc–signs the app;
> a plain `swift run` still works but prints alerts to the console instead of showing
> banners (see [Debugging → Notifications](#notifications)).

---

## How it works

This section assumes you're comfortable with programming but **not** with SwiftUI. If you
already know SwiftUI, skip to [the probe](#how-the-session-number-stays-live-the-usage-probe)
or [Debugging](#debugging).

### The big picture

The app is a small **reactive pipeline**. Data is read from local files, held in two
in-memory "store" objects, and the UI redraws itself automatically whenever those stores
change. Nothing polls the UI; the UI *observes* the data.

```
 ~/.claude.json (cache)  ─┐
 claude -p "/usage"       ├─►  SessionUsageService ─┐
                          ┘    (@Published snapshot) │
                                                     ├─►  SwiftUI views  ─►  menu bar + popover
 ~/.claude/projects/*.jsonl ─►  UsageStore ──────────┘    (auto-redraw)
                                (@Published totals)
```

- **Two data services** own all the state (see below).
- **SwiftUI views** (`MenuBarLabel`, `ContentView`) declare *what the UI looks like for a
  given state*. When the state changes, SwiftUI re-runs the affected view code and diffs
  the result — you never manually "update a label."

### SwiftUI concepts used (a quick glossary)

| Concept | What it means here |
| --- | --- |
| **`MenuBarExtra`** | The SwiftUI "scene" that puts an item in the macOS menu bar. Its `label:` is the always-visible readout; its content closure is the popover that opens on click. We use `.menuBarExtraStyle(.window)` so the content is a real panel (with charts), not a plain menu. |
| **`View`** | A lightweight, disposable *description* of UI (a `struct`). SwiftUI creates and throws these away constantly — they hold no long-lived state themselves. |
| **`ObservableObject`** | A long-lived reference type (`class`) that *does* hold state. Ours are `SessionUsageService` and `UsageStore`. |
| **`@Published`** | Marks a property on an `ObservableObject`. Assigning to it notifies any observing view, which then re-renders. E.g. `SessionUsageService.snapshot` is `@Published`, so writing a fresh snapshot updates the gauge. |
| **`@StateObject` / `@EnvironmentObject`** | How views get a reference to those services. The app creates the services once with `@StateObject` (in `ClaudeUsageWidgetApp`) and injects them with `.environmentObject(...)`; views read them with `@EnvironmentObject`. |
| **`@AppStorage`** | A property wrapper backed by `UserDefaults`. The alert settings (enabled, tiers, scopes) use it so toggling a checkbox persists automatically. Keys live in `AlertSettings.swift`. |
| **`@MainActor`** | "This code runs on the main thread." Both services are `@MainActor` because they publish state the UI reads. Slow work (file reads, running `claude`) is pushed *off* the main actor with `Task.detached` and the result is handed back. |
| **`TimelineView`** | A view that re-renders on a schedule. Used **only** in the popover, to tick the reset countdown once a second. ⚠️ Deliberately **not** used in the menu-bar label — see the warning below. |

### The two data services

Everything the UI shows comes from two `@MainActor ObservableObject`s:

1. **`SessionUsageService`** — owns the `/usage` picture (the hero gauge + weekly windows).
   It combines two inputs into one `@Published snapshot`:
   - the **live session number**, actively fetched by running `claude -p "/usage"` while a
     session is active (see [the probe](#how-the-session-number-stays-live-the-usage-probe));
   - the **cache** (`~/.claude.json`), watched for changes, which supplies weekly/dollar
     windows, and the session number too whenever it is newer than the last probe.

   It also fires [usage alerts](#usage-alerts-toasts) after each snapshot.

2. **`UsageStore`** — owns the token/cost breakdown, parsed from your transcript logs
   (`~/.claude/projects/**/*.jsonl`) on a 15-second timer, over whichever **reporting
   period** is selected (`UsagePeriod`). These are local **estimates**, priced with a table
   in `Pricing.swift`.

### Threading — why it doesn't beachball

The services are `@MainActor`, but they never do slow work on the main thread. Reading
`~/.claude.json`, parsing logs, and running `claude -p "/usage"` all happen inside
`Task.detached(priority: .utility)`, and only the finished value is assigned back to a
`@Published` property (which must happen on the main actor). The project builds clean under
**Swift 6 strict concurrency**.

> ⚠️ **The one non-obvious rule:** never put a `TimelineView` (or any continuously-updating
> content) inside the `MenuBarExtra` **label**. Doing so drives a ~100% CPU main-thread
> relayout loop (`MenuBarExtraHost.requestUpdate` → `NSStatusItem._adjustLength`) and the
> menu becomes an unquittable beachball. The live countdown lives in the popover content
> instead. If CPU spikes, this is the first thing to check.

### Where the data comes from

Two independent local sources — **no network calls from the app, no API keys, no auth**:

1. **Session & weekly limits.** Weekly/dollar windows come from `~/.claude.json` →
   `cachedUsageUtilization.utilization` (Claude Code's own cache of the `/usage` response).
   That cache only refreshes when something asks for usage, so the **live session number** is fetched directly by
   running `claude -p "/usage"` while a session is active. Because `resets_at` is an
   absolute timestamp, the reset countdown stays accurate regardless.
   The **split by product** is the same cache's `seven_day_breakdown`. It's undocumented, so
   if it's missing or changes shape the widget just leaves it out.
   The **plan** behind those limits is read from the same file's `oauthAccount`
   (`organizationType` → Pro / Max / Team / Enterprise, plus `billingType`). It's shown as a
   chip in the header, and when there's no subscription behind the CLI — signed out
   (including an expired login, which the probe detects with `claude auth status`), or
   API/console billing, which has no sliding windows — the gauges, weekly rows, and alerts
   are hidden in favor of a card explaining which case you're in. Nothing reads the Keychain
   (that would raise a system prompt).
2. **Token & cost.** Parsed from `~/.claude/projects/**/*.jsonl`. Assistant responses carry
   a `usage` block (input / output / cache-creation / cache-read tokens); events are
   de-duplicated (by message + request id, so resumed sessions aren't double-counted),
   rolled up by day and model, and priced locally. Costs are **estimates**.

---

## How the session number stays live (the `/usage` probe)

The cache in `~/.claude.json` only refreshes when something asks the CLI for usage, so a
widget that merely mirrored it would look frozen mid-session. To stay live, the widget
**actively asks the CLI** for the current number.

**What runs, and when.** `SessionUsageService` runs `claude -p "/usage"` on launch and every
**~7 minutes** while a Claude Code session is active, and always on popover open and on the
**Refresh** button. `UsageProbe.parse` pulls `Current session: NN% used · … · resets …` out
of the output. Whichever is newer, that value or the cache, drives the gauge.

**It notices when your login ends.** Signed out, `claude -p "/usage"` still exits 0 but
prints no session line. The probe then runs `claude auth status`; if nobody is logged in, the
menu bar shows a warning icon and the popover says "Not signed in to Claude Code". After you
run `/login`, the change to `~/.claude.json` triggers a new probe, usually within a minute or
so. Any other failure keeps the last values and says they couldn't be refreshed.

**It's free.** `claude -p "/usage"` prints current usage **without adding a billable model
turn** (verified: zero billable events added). The only outbound call the app makes is to
the local `claude` binary.

**It stays clean and idle-safe.** Three constraints are built in (all in `UsageProbe.swift`):

- **The timer is gated on an active session.** `sessionActive()` reads the CLI's session
  registry, `~/.claude/sessions/*.json`: a session counts if its process is alive and it is
  working, or went idle less than 10 minutes ago. This includes sessions in an IDE and in the
  background. If the registry is missing or unreadable, it falls back to looking for a
  `claude` process with a TTY. Popover open and **Refresh** skip this check, because claude.ai
  and the desktop app use the same plan while the CLI is idle.
- **No transcript clutter.** Probes run with `--no-session-persistence`. As a backstop they
  also use a fixed working directory
  (`~/Library/Caches/dev.local.claude-usage-widget/claude-usage-probe`), and
  `purgeProbeTranscripts()` deletes any project dir derived from it.
- **No direct API polling.** There is no code path that calls Anthropic on a clock.

**Freshness signals in the UI.** While probing keeps the number current the popover shows a
green **"Live"** pill; once it's older than ~10 min it shows **"as of &lt;time&gt;"** and
the menu-bar % dims — so a held value never masquerades as real-time. When you close the CLI
the number simply holds at its last reading, which is correct.

---

## Usage alerts (toasts)

Optional macOS notifications warn you as a window approaches its limit, so you don't have to
watch the menu bar. Configure them in the popover's **Alerts** section:

- **Master toggle** — turn all alerts on/off.
- **Tiers** — pick thresholds from `70 / 80 / 90 / 95 / 100%` (default: **80 & 95**). Each
  fires its own toast as you cross it.
- **Scope** — **Session** and/or **Weekly** windows (default: both).

**Behavior (rising-edge, no spam).** An alert fires once when a window *crosses* a tier and
won't repeat within the same window. When the window resets, it re-arms automatically. If
several tiers cross at once (e.g. you open the app already at 96%), only the highest fires a
toast — the lower ones are marked done silently. The fired-state is keyed by
`window|tier|reset-period` and persisted in `UserDefaults`, so it survives app restarts.

**Where the logic lives.** `AlertEvaluator.swift` is pure (rising-edge detection, dedup,
pruning) and unit-testable; `AlertSettings.swift` holds the `UserDefaults` keys/defaults;
`UsageNotifier.swift` wraps `UNUserNotificationCenter`. Alerts evaluate on the
[true probe number](#how-the-session-number-stays-live-the-usage-probe), not an estimate.

**Permission & signing.** On first launch the app requests notification permission. macOS
only delivers from a signed bundle, so this only works from the packaged `.app`
(`bundle-app.sh` ad-hoc–signs it). Under a bare `swift run` the notifier prints
`🔔 [alert] …` to the console instead of crashing.

---

## Packaging & auto-start at login

**1. Package into a `.app`**

```bash
./scripts/bundle-app.sh
```

Runs `swift build -c release`, wraps the binary in `dist/ClaudeUsageWidget.app` with an
`Info.plist` (`LSUIElement=true` → menu-bar only, no Dock icon; `LSMinimumSystemVersion=14.0`),
copies in the generated app icon, and **ad-hoc–signs** the bundle (required for notifications).

**2. Install to a stable location**

`dist/` is wiped on every rebuild, so a login item must point at a permanent path:

```bash
cp -R dist/ClaudeUsageWidget.app /Applications/
open /Applications/ClaudeUsageWidget.app
```

**3. Register it as a login item**

```bash
osascript -e 'tell application "System Events" to make login item at end \
  with properties {path:"/Applications/ClaudeUsageWidget.app", hidden:true}'
```

`hidden:true` starts it silently at login. It appears in **System Settings → General →
Login Items**, where you can toggle or remove it. To remove from the command line:

```bash
osascript -e 'tell application "System Events" to delete login item "ClaudeUsageWidget"'
```

**Updating after a code change:** quit the running copy (menu → Quit, or
`pkill -f Applications/ClaudeUsageWidget`), then re-run `./scripts/bundle-app.sh` and
`cp -R dist/ClaudeUsageWidget.app /Applications/`. The path is unchanged, so the login item
keeps working.

> **Note:** the bundle is ad-hoc–signed under `dev.local.claude-usage-widget`. Fine for
> personal use (built locally, no Gatekeeper quarantine), but it will prompt if zipped and
> moved to another Mac.

---

## Debugging

The app is quiet by design, so here's how to see what it's actually doing — especially the
polling and notifications.

### Is it running, and is it healthy?

```bash
# Is the menu-bar app alive? (shows PID, %CPU, state)
ps -o pid,%cpu,stat,etime -p "$(pgrep -f 'ClaudeUsageWidget.app/Contents/MacOS')"
```

**CPU should sit at ~0%.** If it's pegged near 100% and the menu is an unquittable
beachball, that's the `TimelineView`-in-the-label loop described in
[Threading](#threading--why-it-doesnt-beachball) — sample it to confirm:

```bash
sample "$(pgrep -f 'ClaudeUsageWidget.app/Contents/MacOS')" 3   # look for _adjustLength / requestUpdate
```

Can't quit it? If `STAT` shows `X` or `SX`, it's being held by a debugger (e.g. Xcode) —
stop the debug session, or `kill -9 <pid>` once released. Otherwise:

```bash
pkill -f 'ClaudeUsageWidget.app'
```

### Watching the `/usage` probe

The probe runs on popover open, on **Refresh**, and, while a session is active, on launch and
every ~7 min. It's fast (~1–4s), so catch it with a tight poll right after (re)launching:

```bash
open /Applications/ClaudeUsageWidget.app     # or dist/... during dev
widget=$(pgrep -f 'ClaudeUsageWidget.app/Contents/MacOS')
for i in $(seq 1 40); do
  pgrep -P "$widget" | xargs -I{} ps -o args= -p {} 2>/dev/null | grep -q '/usage' \
    && { echo "probe firing"; break; }
  sleep 0.3
done
```

Confirm it leaves **no transcript clutter** behind (should print nothing):

```bash
ls ~/.claude/projects/ | grep -i probe
```

Run the exact command the app runs, to see the raw output it parses:

```bash
PROBE_DIR=~/Library/Caches/dev.local.claude-usage-widget/claude-usage-probe
( mkdir -p "$PROBE_DIR" && cd "$PROBE_DIR" && claude -p "/usage" --no-session-persistence )
# Expect a line like:  Current session: 3% used · 7m of 5h · resets Dec 17 at 2:50pm (America/Denver)
# No such line? Check the login:
claude auth status
```

**Probe never fires?** Check the two gates:

```bash
which claude      # the app resolves this via a login shell; empty PATH ⇒ no probe
# Is a session active? (a live pid that is not idle, or went idle < 10 min ago)
jq -c '{pid, kind, status, statusUpdatedAt}' ~/.claude/sessions/*.json
```

If `which claude` works in your shell but the *bundled app* can't find it, the app falls
back to `/opt/homebrew/bin`, `/usr/local/bin`, and `~/.local/bin` — symlink `claude` into
one of those.

### Inspecting the cache (weekly + fallback)

The session gauge prefers the live probe, but weekly windows and the fallback come from the
cache. Read it directly:

```bash
python3 -c "import json;print(json.dumps(json.load(open('$HOME/.claude.json'))['cachedUsageUtilization'],indent=2))" | head -40
```

`fetchedAtMs` is the cache age. It can be old, or missing right after `/login`, until something
asks for usage again; the probe does that. The fastest end-to-end check of the reader is the headless dump:

```bash
swift run ClaudeUsageWidget --dump      # prints the parsed session/weekly windows + token totals
```

### Notifications

```bash
# Has the notification prompt been answered, and is it allowed?
python3 - <<'PY'
import subprocess, plistlib
d = plistlib.loads(subprocess.run(['defaults','export','com.apple.ncprefs.plist','-'],capture_output=True).stdout)
hit = [a for a in d.get('apps',[]) if 'claude-usage-widget' in str(a.get('bundle-id','')).lower()]
print(hit or "not in ncprefs → prompt not answered yet (status = notDetermined)")
PY
```

**Force a toast without waiting to hit a real limit.** Temporarily arm a tier *below* your
current usage, clear the fired-state, and relaunch (the alert evaluates against the fresh
probe on launch):

```bash
defaults write dev.local.claude-usage-widget alertTiersCSV -string "0,80,95"  # 0 fires immediately
defaults delete dev.local.claude-usage-widget alertFiredKeys 2>/dev/null
pkill -f 'ClaudeUsageWidget.app'; open /Applications/ClaudeUsageWidget.app
# → banner "Session · 5-hour window at 0%". Then restore:
defaults write dev.local.claude-usage-widget alertTiersCSV -string "80,95"
defaults delete dev.local.claude-usage-widget alertFiredKeys 2>/dev/null
```

> The alert fires on launch *as auth is still being granted*; macOS won't retroactively show
> a notification posted before permission existed. If you're granting for the first time,
> click **Allow**, then relaunch so the next fire lands with permission in place.

Inspect all current alert settings:

```bash
defaults read dev.local.claude-usage-widget
```

Under a bare `swift run`, alerts can't use the system and print `🔔 [alert] …` to the
console — a quick way to test the crossing logic without the bundle.

### Reading the system log

The app itself logs little, but you can watch what it spawns and what the notification
daemon does:

```bash
# Live stream of anything the app or the notification daemon emits:
log stream --predicate 'process == "ClaudeUsageWidget" OR process == "usernotificationsd"'

# After the fact (last 5 min):
log show --last 5m --predicate 'process == "usernotificationsd"' | grep -i claude
```

### Common issues

| Symptom | Likely cause / fix |
| --- | --- |
| Menu is a beachball, ~100% CPU, can't quit | `TimelineView` in the menu-bar label — keep ticking content in the popover only |
| Gauge shows an old % and won't update | No active session detected, or `claude` not found → probe isn't running. Click **Refresh**, then check `which claude` and the session check above |
| Warning icon / "Not signed in to Claude Code" | Your login expired or you logged out. Run `claude`, then `/login` |
| Popover says "run `/usage` once" | Cache empty *and* no probe result yet — open a Claude Code session, then Refresh |
| No notifications appear | Running a bare `swift run` (unsigned) instead of the bundled app, or permission is `notDetermined`/denied — see [Notifications](#notifications) |
| Probe transcripts piling up | `purgeProbeTranscripts()` not running — check `ls ~/.claude/projects | grep probe`; safe to delete those dirs manually |
| `%CPU` fine but numbers feel slightly behind | Expected — the probe cadence is ~7 min; hit **Refresh** for an immediate read |

---

## Cost estimates

Costs are **estimates**. Prices live in `Sources/ClaudeUsageWidget/Pricing.swift` (USD per
1M tokens) and are matched by model family and version. An unlisted version uses the newest
listed rate in its family. Cache-creation tokens are priced at a single "cache write" rate. Edit that file to keep
rates current or add models.

## File layout

| File | Role |
| --- | --- |
| `SessionUsage.swift` | `UsageWindow` / `SessionUsageSnapshot` / `UsageSeverity` / `WeeklyBreakdown` — the `/usage` model |
| `SessionUsageReader.swift` | Decodes `cachedUsageUtilization` from `~/.claude.json` |
| `UsageProbe.swift` | Active `claude -p "/usage"` fetch: session detection, login check, parse, transcript purge |
| `Overage.swift` | Extra-usage/spend model + the pure burn-rate forecast (`OverageForecast`) |
| `UsagePeriod.swift` | Reporting-period enum (session/day/week/month) + its `UserDefaults` settings |
| `AccountInfo.swift` | Plan/auth model: `Auth` (subscription / API / signed-out) + plan-name mapping |
| `AccountReader.swift` | Reads `oauthAccount` from `~/.claude.json` (plan, billing type, display name) |
| `AppInfo.swift` | Bundle identifier (with a `swift run` fallback), used to namespace files under `~/Library` |
| `SessionUsageService.swift` | `@MainActor ObservableObject`: probes (7 min, gated) + file-watches the cache, publishes the snapshot, fires alerts |
| `AlertSettings.swift` | `UserDefaults` keys + defaults for the alerts feature |
| `AlertEvaluator.swift` | Pure rising-edge tier logic (crossing, dedup, prune) — unit-testable |
| `UsageNotifier.swift` | `UNUserNotificationCenter` wrapper (bundle-guarded) |
| `LogParser.swift` | Reads/decodes transcripts, de-dups, and aggregates (pure functions) |
| `Models.swift` | Token value types: `UsageEvent`, `DailyUsage`, `UsageTotals`, `ModelUsage` |
| `Pricing.swift` | Editable per-model pricing table + display names |
| `UsageStore.swift` | `@MainActor ObservableObject` that re-parses the token logs on a 15s timer |
| `ContentView.swift` | Popover UI: session hero, weekly rows, alerts settings, local-activity charts |
| `MenuBarLabel.swift` | The compact menu-bar readout (severity-tinted icon + session %) |
| `Theme.swift` | Severity and product colors, `RingGauge`, `WindowRow`, `ProductBreakdown` |
| `Formatters.swift` | Token / USD / countdown / clock formatting |
| `DateUtil.swift` | Tolerant ISO-8601 parsing (millis + microsecond offsets) |
| `DumpMode.swift` | `--dump` headless summary |
| `ClaudeUsageWidgetApp.swift` | App entry: `MenuBarExtra` scene, service wiring, notification setup |
