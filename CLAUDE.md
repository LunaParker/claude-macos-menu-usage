# CLAUDE.md - Menu Bar Usage for Claude

## Project Overview

A native macOS menu bar app (SwiftUI) that displays Claude Code usage quotas — the weekly limit, plus the 5-hour session (Pro and Max; verified Ultra accounts have none) and the model-scoped Fable weekly limit (Max and Ultra) where the plan has them — by polling the undocumented `/api/oauth/usage` endpoint using OAuth credentials stored in the macOS login keychain by the `claude` CLI.

- **Bundle ID:** `com.shyowlstudios.ClaudeUsage`
- **Product name:** `Menu Bar Usage for Claude`
- **Minimum macOS:** 26.4
- **Language mode:** Swift 6, default actor isolation `MainActor`, Approachable Concurrency
- **Sandbox:** Disabled (required to launch `/usr/bin/security` to read Keychain items written by `claude` CLI)
- **Hardened runtime:** Enabled
- **No external dependencies** — pure SwiftUI + Foundation

## Project Structure

```
ClaudeUsage/
  MenuBarUsageForClaudeApp.swift — @main app: scenes, owns UsageStore, StatusStore and
                                   NotificationManager, launch-time side effects
  AppLifecycle.swift             — LaunchContext (unit-test host detection), SingleInstance,
                                   AppReset (factory reset)
  Settings.swift                 — SettingKey<Value> + SettingsKeys (keys with defaults),
                                   @AppStorage/UserDefaults helpers, PreferenceMigrations, WindowIDs
  MenuBarLabel.swift             — Menu bar gauge icon + MenuBarContent text; starts polling
                                   or opens onboarding
  MenuBarContent.swift           — MenuBarMetric (with the choices an account's quotas allow)
                                   and what sits beside the gauge: percentage, warning or reset
                                   countdown
  UsageStore.swift               — @Observable store: polling, refresh triggers, credential cache,
                                   fetch outcomes, background-refresh state machine
  UsageState.swift               — UsageFailure, UsagePresentation, AuthPhase, RefreshPolicy
  UsageAPI.swift                 — Wire format, UsageFetching, UsageAPIClient, date decoding
  LimitResetsAPI.swift           — Limit resets (`cedar_ember`) wire format, LimitResetsFetching,
                                   LimitResetsClient
  LimitResets.swift              — Held resets, ResetVisibility, ResetsPresentation and its wording,
                                   ResetsRefreshPolicy
  ResetAlerts.swift              — Limit reset notification decisions, persistence, wording
  UsageSnapshot.swift            — Display model and its builder
  UsageIntents.swift             — App Intents: Get/Refresh Claude Usage, ClaudeUsageEntity,
                                   App Shortcuts phrases
  UsagePace.swift                — A bar's elapsed window share and straight-line projection
  HTTPClient.swift               — Ephemeral session shared by both clients, RetryAfter,
                                   RateLimitPolicy, ResponseDiagnostics (error-response log line),
                                   LegacyURLCache cleanup
  KeychainCredentials.swift      — ClaudeCredentials, CredentialSource/KeychainCredentialSource
                                   (off-main reads), KeychainCredentialStore (security CLI,
                                   SecItemCopyMatching, ~/.claude/.credentials.json),
                                   TokenFingerprint
  ClaudeCLI.swift                — ClaudeCLILocator, ClaudeCLIVersion, RefreshStrategy,
                                   ClaudeCLIRefresher (launch + timeout),
                                   CredentialRefreshing/ClaudeRefreshService
  ProcessRunner.swift            — Short-lived helper processes with a kill timeout
  Scheduler.swift                — Delayed main-actor work behind a protocol (tests run it on demand)
  DisplaySleepMonitor.swift      — Display sleep/wake tracking (DarkWake keeps displays off)
  NotificationManager.swift      — macOS notifications: usage and reset alerts, auth-lost, test banner
  ThresholdTracker.swift         — Pure alert decisions for one quota's window
  UsageAlerts.swift              — One tracker per quota, persistence, alert wording
  StatusStore.swift              — status.claude.com: components, snapshot, client, store
  DiagnosticLog.swift            — Diagnostic log (unified log + file + in-memory list), LogSink
  DiagnosticLogView.swift        — Diagnostic Log window
  UsagePopoverView.swift         — Popover: quota bars, Extra Usage card, failure views, status row,
                                   CapsuleBar, MenuBarPanel
  LimitResetViews.swift          — Popover: limit reset row and at-limit card
  SettingsView.swift             — Settings window: General, Notifications, Developer tabs
  SettingsControls.swift         — Controls shared by Settings and setup: the menu bar pickers'
                                   resolved binding, PollIntervalSlider, LaunchAtLoginToggle,
                                   MonitoredServiceToggle, permission banner
  OnboardingWindowView.swift     — Setup window: welcome page (consent before the first Keychain
                                   read), page navigation
  SetupPages.swift               — The optional setup pages: menu bar, alerts, service status,
                                   refresh and startup
  SetupChoices.swift             — PollInterval, ServiceStatusMode, AlertPreset, SetupStep
  BrowserHelper.swift            — Opens links in the preferred browser
  ClaudeUsage.entitlements       — Disables sandbox, hardened runtime defaults
  Assets.xcassets/               — App icon (white gauge on orange gradient), accent color
ClaudeUsageTests/                — Swift Testing suites; Support/ holds fakes and stubs
scripts/deploy.sh                — Release build, install to ~/Applications, relaunch
```

### Architecture

- **UsageStore** is the single source of truth. All views observe it via `@Environment`. It takes its collaborators through `UsageStore.Dependencies` (credential source, fetcher, resets fetcher, installed `claude` version, refresher, notifier, scheduler, display state, clock, defaults, log), so the tests drive it with fakes and read its log lines.
- The store keeps `snapshot` (last good data) and `failure` (a typed `UsageFailure`) side by side. `UsagePresentation` decides what the popover shows: failures only the user can fix (signed out, unreadable credentials, sign-in expired, `claude` not found) replace the bars; transient ones (offline, server error, unexpected response, 429, a refresh in progress) keep them with a footer notice. The menu bar keeps the last values through a transient failure but drops data older than 30 minutes.
- Every refresh goes through `refresh(trigger:)`. Triggers are `.poll`, `.popover` (debounced 60 s against the last success), `.manual` ("Try again", the Reauthenticate notification and Force Refresh, via `manualRetry()`), `.retry`, `.postRefresh`, `.wake` (debounced like `.popover`) and `.intent` (an App Intent: like `.manual`, but skipped while the displays sleep). A cancelled request (a Shortcut stopped mid-run) is not a failure. Guards, in order: re-entrancy (a `.postRefresh` or `.manual` call that arrives mid-refresh reruns once it ends), display sleep (everything except `.manual` is skipped while the displays are asleep), the debounce, then the 429 cooldown.
- Transient failures retry after 30 s, doubling up to the poll interval; a success cancels the retry.
- **Polling** runs through the `Scheduler`: `startPolling()` fetches at once, each `.poll` books the next one `pollInterval` later, and every success, whatever its trigger, rebooks it a full interval out (or at the quiet pace below), so a popover open, a retry or a Shortcut replaces the next poll instead of adding a request. `reschedulePolling()` (the slider) rebooks without fetching; `stopPolling()` cancels the booking.
- **Bookings:** cancelling a `ScheduledWork` stops only its wait. Once the work has started it runs to the end, because a refresh that succeeds cancels the retry or post-refresh booking it may be running in. Cancelling that task used to fail the limit-resets request that follows a recovered token (four times between 2026-12-03 and 12-06).
- **Quiet pace:** once the last fetch worked and no reading has moved for 15 minutes (`PollInterval.idleSeconds`), polls are booked 15 minutes apart instead of at the chosen interval. Don't raise that ceiling: the menu bar drops data older than 30 minutes (`UsagePresentation.menuBarStaleLimit`), so a slower pace would blank it between polls. A reading has moved when a bar's fill or the Extra Usage spend changes, or a bar appears or goes away (`UsageSnapshot.hasSameReadings`); reset times don't count, since they jitter. Being asked ends it at once: a popover open (even one whose fetch is debounced), a display wake, a manual refresh or a Shortcut that fetches rebooks the poll at the chosen interval (`Trigger.isAsking`). A failed fetch keeps the chosen interval. While a quota is at 100%, the quiet bookings are timed so a poll lands exactly a minute after the soonest such reset (`UsageStore.quietDelay(chosen:target:)`), so the menu bar countdown and the reset alert aren't late, and a weekly lockout days long doesn't hold polling at full rate. Each booking leaves a span that gaps of the chosen interval to 15 minutes fill exactly (k gaps fill anything from k × chosen to k × 15 min), so no gap is shorter than the chosen interval. Shortening only the last gap isn't enough: at a 10-minute interval it still lands up to 10 minutes late. A chosen 15 minutes can't be timed, so its poll can land up to 15 minutes after the reset; when a quiet spell starts too near a reset for any split to fit, the chosen interval is booked. The cost is that an alert can come up to 15 minutes after usage picks up from a quiet spell. From 2026-12-01 to 12-05 the app made about 300 requests a day, 12 to 13 an hour at 3 AM as at 3 PM, because this Mac's displays rarely sleep.
- **App Intents:** "Get Claude Usage" and "Refresh Claude Usage" (Shortcuts, Spotlight, Siri) call `UsageStore.currentUsage(refreshFirst:)`, which fails before onboarding, fetches when there's no data, when asked or when the quiet pace has let the data age past the chosen interval, awaits a fetch already in flight rather than starting another, withholds data on hand once the failure needs the user (as the popover does), and otherwise throws the store's `UsageFailure` as a `UsageRequestError` that Shortcuts can show (plain text, Markdown stripped). The app registers the store with `AppDependencyManager` so intents get it via `@Dependency`. `ClaudeUsageEntity` is a transient entity whose properties "Get Details" exposes (the session ones are nil on a plan without a session); the dialog is the spoken summary. Refresh goes through the `.intent` trigger, so the 429 cooldown and display sleep still apply.
- **Menu bar:** `MenuBarContent` is pure: snapshot, `MenuBarMetric` (`off`, `highest`, `session`, `weekly`, `scopedWeekly`) and the clock in; gauge symbol (from the peak), text and accessibility label out. While any quota is at 100% with a future reset, the text is the time until the soonest such reset ("↻ 1:12" under a day, "↻ 2d 3h" beyond) whatever the metric. The warning triangle marks a quota at 90–99% that isn't the one shown. `MenuBarLabel` re-renders from a `@State` clock advanced every minute; never put a `TimelineView` in a `MenuBarExtra` label, it drives the host's update loop at full CPU. `PreferenceMigrations` turns the old `showSessionPercentInMenuBar` into `menuBarMetric = session`.
- **Plan-dependent choices:** `MenuBarMetric.resolved(for:)` turns a choice the snapshot has no bar for (the session on a verified Ultra account, the model limit on Pro) into `highest`, and never rewrites the stored value, so the choice comes back if the quota does (another account, an unverified Ultra account). `options(for:)` offers only the choices that resolve to themselves, all of them before data arrives. Settings (from the store's last snapshot, even a stale one) and setup (from the live one) bind their pickers through `Binding.resolved(for:)`, so the checked choice is the one the menu bar shows and never a missing tag. Don't detect plans by name: the Keychain still reports Ultra as `max` / `default_claude_max_20x`.
- **Pace:** `UsagePace` takes a bar and the clock. The window starts 5 h (session) or 7 d (weekly, model-scoped) before `resetsAt`; the elapsed share is drawn as a tick on the bar, and the caption says "On pace" or when usage reaches 100% at a straight-line rate from the window's start. There is no verdict before 5% of the window has elapsed (the ratio is noise) or once the bar is full. Both re-render each minute with the reset countdown. `showPaceOnBars` (General → Popover, on by default) turns both off, leaving the bars as they were before.
- **Display sleep:** the poll timer would otherwise fire in DarkWake, the brief maintenance wakes during sleep, where nobody sees the result and a launched `claude` freezes mid-refresh when the Mac sleeps again. `DisplaySleepMonitor` follows `screensDidSleep`/`screensDidWake`; five seconds after the displays wake the store fetches once (never before onboarding has finished).
- A 401/403 on a cached token is treated as a possible token rotation first: the store re-reads the Keychain and silently retries once if it finds a different, unexpired token (Claude Code rotates the access token on every refresh and the old one is rejected immediately). Only if that fails does the background refresh start. A 429 gets the same re-read and single retry before its cooldown starts (see Rate-limit handling).
- The cached token is trusted only while it has more than 10 minutes left (`tokenRereadMargin`, on the store's clock); inside that window every request re-reads the Keychain first. Claude Code renews its token 5 minutes before expiry, so the first request after a renewal carries the new token instead of the revoked one.
- Onboarding gates polling — Keychain access only happens after the user completes onboarding. The flag is one global key (`hasCompletedOnboarding`); `PreferenceMigrations` carries over the old bundle-path-scoped keys. Migrations run first in `App.init`, before `NotificationManager` loads the alert trackers.
- **Setup window:** the welcome page's Continue is the consent step: it sets the flag and starts polling, then four optional pages follow (what the menu bar shows, usage alerts, service status, refresh interval and launch at login), each applying its choices as they're made, with live previews once data arrives. Back never returns to the welcome page. "Run Setup Again…" in Settings → General reopens the window at the first setup page (`SetupStep.first`); existing users aren't shown it otherwise. The pages map onto the existing keys through pure types: `AlertPreset` (offers "Custom" when the three threshold switches match no preset, so setup never silently changes them) and `ServiceStatusMode` (Never leaves the degraded-only switch alone).
- **Poll interval:** a slider over `PollInterval.stops` (5, 10, 15 minutes) in both setup and Settings; it reschedules polling when it changes. The store honours any stored value from 300 to 900 seconds and falls back to 300 otherwise (an old 2–4 minute setting reads as 5 minutes; no migration). Five minutes is the floor: at 3 minutes plus popover opens (29–33 requests an hour, with Claude Code's own `/api/oauth/usage` calls on top) the endpoint sent four 429s in two days, the last with `Retry-After: 3600` (2026-10-11/12), and none in three days at ~4 an hour.
- **Limit resets** (display only): after a usage success, `ResetsRefreshPolicy` decides whether to check the resets: never checked, an hour since the last attempt, or five minutes since one when a bar dropped, its window moved or it reached 100% (some resets only become usable at a limit). The store keeps `limitResets` (nil before a check or when none are offered), `limitResetsCheckedAt` and `limitResetsUnavailableReason`. A failed resets request keeps the last answer and never touches `failure`, the bars or the 429 cooldown; resets requests count in `networkRequestCount`. The first success after a 429 cooldown skips the check; one that was due then is made at the success after it. Once a first answer is in, each success passes the resets (plus the Developer tab's fake one) to `notifier.evaluateResets`. While Show limit resets is Never and all three reset alerts are off, nothing would use the answer, so the request isn't sent: the store drops what it held (`limitResetsUnavailableReason` says why), clears the attempt time so switching one back on checks at the next success, and calls `notifier.resetChecksStopped()`.
- **Which resets show:** a reset applies to the bars in its `clears` list (`five_hour` → session, `seven_day` → weekly, `seven_day_overage_included` → the model-scoped limit, Claude Code's own mapping), so Fable resets follow only the Fable bar while the weekly reset follows both. `showLimitResets` (General → Popover): Always (default), From 75% used, At the limit, Never; the threshold modes keep a reset when a bar it clears is at or above 75% or 100%. `ResetsPresentation` turns that into one row under the bars (count, and the next to expire), or a card under the first bar at 100% that a surfaced reset clears, naming the most targeted reset (fewest limits cleared, then soonest to expire) with the others as a footnote. The row and card only link to claude.ai/settings/usage.
- Notification actions go through the store: the app wires `NotificationManager.reauthenticateHandler` to `UsageStore.manualRetry()`, which re-reads the Keychain afterwards. Never launch the refresh directly from a notification.

## Usage API

The app polls `GET https://api.anthropic.com/api/oauth/usage` (undocumented endpoint used by Claude Code itself).

**Required headers:**
- `Authorization: Bearer <accessToken>`
- `anthropic-beta: oauth-2025-04-20`
- `User-Agent` identifying the app, `MenuBarUsageForClaude/<CFBundleShortVersionString> (macOS menu bar)`

**Response shape (`UsageResponse`):**
- `five_hour` / `seven_day` — the legacy windows (`utilization` 0–100, `resets_at`; also `limit_dollars`/`used_dollars`/`remaining_dollars` and `locked_reason`, all null on Max and not decoded). `five_hour` is null on verified Ultra accounts, which have no `session` entry either, so `UsageSnapshot.session` is optional: built from a `session` entry, else from a `five_hour` window with a non-null `utilization` (Claude Code's own rule for showing a window), else absent. The weekly bar is always built.
- `limits` — the newer description of the same quotas: one entry per quota with `group`, `kind` (`session`, `weekly_all`, `weekly_scoped`), integer `percent`, `resets_at`, `scope.model.display_name` for scoped ones, `severity` and `is_active`. **The array wins per bar**; a bar missing from it falls back to its legacy window. The model-scoped weekly quota (currently Fable, Max 5x and Ultra) exists **only** here; the bar is presence-gated, titled from the API, and if several `weekly_scoped` entries ever appear the fullest is shown. The array decodes leniently (`LenientArray`): a malformed entry is skipped and counted in `droppedLimitEntries`, never fatal.
- `extra_usage` — paid overflow credits (used, remaining, monthlyLimit).

Observed 2026-10-11 and deliberately not used: `is_active` was `true` for the session and `false` for both live weekly limits (in a July sample it was `true` only on Fable, then the fullest), so it most likely flags the binding limit, does **not** mean "applies to this plan", and must not hide bars; `severity` has only been seen as `"normal"`. Also present: `seven_day_breakdown` (weekly usage by surface: Claude Code, Chats, Cowork, Other, with `window_started_at` = `resets_at` − 7 d), `weekly_scoped_shares` (the scoped allowance as a share of the weekly), `spend` (credits in minor units with a currency), `seven_day_opus`/`seven_day_sonnet` and a dozen null flag fields. "Copy Last Response" on the Developer tab puts the latest raw JSON on the clipboard (kept in memory only; it holds no credentials).

Observed 2026-10-31, after Max 20x became the Ultra plan: `five_hour` null and no `session` entry, `is_active` `true` on the fuller weekly limit (46% against Fable's 15%, consistent with the binding-limit reading), and a new top-level `pace` (null). The Keychain credentials still read `subscriptionType: max` and `rateLimitTier: default_claude_max_20x`. Anthropic's Ultra article says only verified accounts lose the 5-hour limit; unverified ones keep a temporary one until verification.

The response is decoded into a `UsageSnapshot` with pre-computed `Bar` values (fraction 0...1, percent label, reset time). `peakUtilization` (max of all bar fractions) drives the menu bar icon variant.

**Networking:** both API clients send through `HTTPClient`, an ephemeral `URLSession` with no URL cache and no cookie storage. `URLSession.shared` used to write every response, with its request (bearer token included), into `~/Library/Caches/com.shyowlstudios.ClaudeUsage/Cache.db`; launch deletes that cache and sets `URLCache.shared` to zero capacity. The usage request times out after 20 s, the status request after 10 s.

### Limit resets (`cedar_ember`)

The resets claude.ai's Usage page lists ("Weekly reset", "Fable reset · 2") come from the same endpoint: `GET /api/oauth/usage?cedar_ember=1&skip_spend=1` fills a top-level `cedar_ember` block that a plain request leaves null (`skip_spend` drops `spend` and `extra_usage`). The block is only filled for Claude Code's surface: with the app's own User-Agent it answers `eligible: false, ineligible_reason: "surface"`, and `x-app: cli` alone doesn't change that. `LimitResetsClient` therefore sends `User-Agent: claude-cli/<installed version> (external, cli) MenuBarUsageForClaude/<version> (macOS menu bar)` and `x-app: cli`, so Anthropic counts these requests as Claude Code. The version matters (`ineligible_reason` can be `cli_version`): `ClaudeCLIVersion` reads it from the native installer's `versions/<v>` symlink target or npm's `package.json`, never by launching `claude`, and without one nothing is sent. `HTTPClient` keeps a User-Agent the request already set.

- Block fields used: `eligible`, `ineligible_reason`, and per grant `id`, `resets_left`, `starts_at`, `ends_at`, `clears`, `paused`, `usable_now`. A reset counts when it has some left, has started, hasn't expired, isn't paused or cooling down, and clears a limit the app knows. Grants decode leniently.
- Also present and unused: `at_limit`, `exhausted`, `next_grant_id`, `weekly_resets_at`, `cooldown_until`, `event_props` (surface, tier, tenure), `paused_held`, and per grant `label`, `resets_total`, `type` (`session`/`weekly`/`full`), `gives_back_weekly` (Fable resets: true), `use_requires_limit`, `percent_used`, `blocking`, `arm`, `unavailable_reason`.
- **Never call the claim endpoint** (`POST /api/organizations/{org}/reset_rate_limits`), in the app or while testing. Resets are used on claude.ai.

**Rate-limit handling:** HTTP 429 responses set a cooldown (`rateLimitedUntil`) using the `Retry-After` header with a 60-second floor (`RateLimitPolicy`). The popover and the Developer tab show a live countdown during cooldown (`RateLimitCountdown.format`: "4m 12s", or "1h 00m" from an hour on, minutes rounded up like the menu bar's countdown). Before the cooldown starts, the store re-reads the Keychain and, if it holds a different, unexpired token, retries once with it; a second 429 starts the cooldown from its own `Retry-After`. Each cooldown started since the last successful fetch doubles the next one, up to an hour (a longer `Retry-After` is kept as is): without a usable hint that runs 5, 10, 20, 40, then 60 minutes. The first success after a cooldown leaves out the limit-resets request, and a check that was due then is made at the next success. On 2026-12-05 five usage 429s carried `Retry-After: 0`, which reads as no hint. With a flat 300 s cooldown and a 300 s poll, the next request left 40 ms after the cooldown ended and drew a second 429 (14:33), and the resets request sent behind the first good poll drew one too (19:12). On 2026-11-15 and 11-16 both 429s (`Retry-After: 3600`) answered the app's first request after Claude Code renewed its token, sent with the revoked token while several Claude Code sessions were busy. The same request with Claude Code idle got a plain 401, and the new token answered 200 while the app was still cooling down.

## Keychain Credentials

OAuth credentials are stored by the `claude` CLI in the macOS login keychain:
- **Service:** `Claude Code-credentials`
- **Class:** `kSecClassGenericPassword`

**Reading credentials:** The app reads credentials by shelling out to `/usr/bin/security find-generic-password` rather than calling `SecItemCopyMatching`. When Claude Code writes the keychain item, `/usr/bin/security` ends up on the item's ACL, so subsequent reads via the same binary succeed silently — no macOS Keychain access prompt. A two-pass lookup tries the current macOS username as the account field first (the post-refresh entry), then falls back to no account filter (the initial-login entry). If both `/usr/bin/security` passes fail, the app falls back to `SecItemCopyMatching` (which may trigger a Keychain prompt but ensures the app still works if the ACL changes). `KeychainCredentialSource` runs all of this on a background queue, never the main thread, and `security` is killed if it takes longer than 5 s.

**Plaintext fallback:** When a Keychain write fails (a non-zero `security` exit; a timeout doesn't count), Claude Code writes the same JSON to `~/.claude/.credentials.json` and **deletes the Keychain item**. Its next successful Keychain write moves the credentials back and deletes the file. So when `SecItemCopyMatching` also reports the item missing, `load()` reads that file (`KeychainReadMethod.credentialsFile`). The file also holds MCP servers' OAuth tokens (`mcpOAuth`), so it can exist without a `claudeAiOauth` entry, which reads as not signed in.

**JSON envelope shape:**
```json
{
  "claudeAiOauth": {
    "accessToken": "...",
    "refreshToken": "...",
    "expiresAt": 1234567890000,   // milliseconds since epoch
    "scopes": ["..."],
    "subscriptionType": "max",    // or "pro", etc.
    "rateLimitTier": "..."
  }
}
```

`ClaudeCredentials` deliberately doesn't decode `refreshToken`: the app never uses it, so it never holds it. `isExpired` compares `expiresAt` (ms) to the current time.

**Background refresh:** When the token is unusable (expired, or rejected with no rotated replacement in the Keychain), the store launches `claude mcp list` so Claude Code refreshes its own token and writes it back to the Keychain. Bare `claude` needs a TTY and never reaches the OAuth refresh; `claude auth status` only reports cached state. Don't switch commands without proving the refresh against a genuinely expired token.

- `ClaudeCLILocator` finds the binary without a shell: the cached path (`claudeCLIPath` in defaults), then `~/.local/bin` (native installer), `~/.claude/local`, Homebrew, npm, Bun and Volta locations. When none has it, a background login-shell `command -v claude` finds and caches it.
- The first attempt of an outage launches `claude` directly, with its folder first on PATH. Every later attempt uses the proven login-shell launch: `<shell> -i -l -c 'command -v claude >/dev/null 2>&1 || exit 127; exec claude mcp list'`. Exit 127 means `claude` isn't on the login shell's PATH.
- `claude` runs in an empty per-user folder under `$TMPDIR` (`ClaudeUsage-refresh`), not `/tmp`: anyone can write to `/tmp`, and Claude Code reads project config such as `.mcp.json` from its working directory. Either way it stays out of TCC-protected folders.
- stdin/stdout/stderr go to `/dev/null`. A 30-second timeout, on the suspending clock so time asleep doesn't count, kills a hung process.
- The store's `AuthPhase` drives the flow: `.ok` → `.refreshing(attempt, pid, strategy)` → `.checking` when the process exits (the Keychain is re-read once, 2 s later) → back to `.ok`, or `.waiting(failedAttempts, until)`. `RefreshPolicy` sets the backoff: a failed direct launch retries through the login shell 30 s later without telling the user; a failed login-shell launch posts "Authentication Lost" (once per outage) and backs off 5, 5, 15, then 60 minutes. Exit 127 shows "Couldn't find the claude command" and re-checks hourly. A manual retry skips the wait.
- A success in any phase ends the outage and only **detaches** from a still-running process; its exit is ignored because its pid no longer matches. Never signal it: SIGTERMing `claude` mid-write fails its Keychain write and triggers the plaintext fallback above. That happened on 2026-09-26, when a kill landed as the CLI resumed after a DarkWake. Only the 30-second timeout kills the process.
- `NotificationManager.authenticationRestored()` removes a delivered "Authentication Lost" banner once credentials work again; launch clears one left over from a previous run.

## Notification Threshold Logic

`UsageAlerts` keeps one `ThresholdTracker` per quota (session, weekly, model-scoped weekly) and decides which alerts are due; `NotificationManager` delivers them and saves the trackers (under `alertTracker.<kind>` in defaults) whenever they change, so a relaunch in the same window doesn't repeat an alert. `PreferenceMigrations` moves the older single `sessionAlertTracker` to the session key.

- **Thresholds:** 50%, 75%, 90% of a quota's capacity (each individually toggleable in Settings), applied to every quota switched on under "Quotas to Watch" (all three by default). The session and model-scoped trackers are only evaluated when the snapshot has their bars.
- **Deduplication:** each threshold fires at most once per window, per quota. A reading that passes several thresholds at once sends one alert, for the highest, and marks the rest as fired. A crossing waits, unconsumed, until the threshold and its quota are enabled and notification permission is granted.
- **Wording:** `UsageAlerts.Alert.message(now:)` names the quota ("current session", "weekly", "<API title> weekly") and appends when it resets, by calendar day (`ResetWording`): "at 3:00 PM" today, "tomorrow at 2:00 AM", the weekday beyond. The pace caption and the Siri summary use the same rule. Identifiers are `usage-threshold-<kind>-<percent>` and `usage-reset-<kind>`, so quotas don't replace each other's banners.
- **Window rotation detection:** Compares `resetsAt` timestamps with a 2-second tolerance (the API jitters fractional seconds between responses; windows are hours or days apart so this is safe). When a quota's window rotates:
  - If the previous window reached 100% (`sawCapacity`), a "capacity reset" notification fires (if enabled)
  - The fired set is re-seeded with the thresholds already exceeded except the highest, so a launch or new window fires at most one alert
  - `sawCapacity` is cleared
- **Authorization:** Requests notification permission on first toggle; shows "Open Notification Settings" if previously denied

**Limit reset alerts** (`ResetAlerts`, saved under `resetAlerts`; Notifications → Limit Resets):
- **Reset available at a limit** (on by default): a watched quota at 100% that a held reset clears, once per window (same 2-second tolerance), naming the most targeted reset.
- **Reset about to expire** (on): once per reset, from three days before it expires.
- **New reset** (off): once per reset. The first check only records the resets already held, and new ones are recorded even while the alert is off or permission is missing, so switching it on later can't flood. When the checks stop because nothing wants the resets, `ResetAlerts.forgetSeenGrants()` makes the first check afterwards record only, too; announced expiries and at-limit windows are kept.
- At-limit and expiry alerts that can't be delivered stay due, like the thresholds. All three use the threshold category, so they carry "Manage Usage". Identifiers: `limit-reset-at-limit-<kind>`, `limit-reset-expiring-<limits>`, `limit-reset-new-<limits>`.
- Developer → Limit Resets → "Simulate a weekly limit reset" (`simulateLimitReset`) adds a fake reset that clears only the weekly limit and expires eight days after the start of the day, to the popover and these alerts. Nothing is sent to Anthropic.

## Diagnostic Log

`DiagnosticLog.log(_:_:)` works from any thread and stamps the entry when called. Each entry goes to:
- the unified log (subsystem `com.shyowlstudios.ClaudeUsage`, one category per log category, messages public);
- `~/Library/Logs/ClaudeUsage/diagnostic.log` (millisecond timestamps, trimmed to the newest 256 KB whenever it passes 512 KB);
- the Diagnostic Log window's list (newest 500, kept in time order).

Tokens are named by `TokenFingerprint` (the first 8 hex characters of the token's SHA-256), never written out. Each request line names its trigger, token and expiry; Keychain reads log the token, its expiry time and when it changed since the last read. Every non-200 response from either client logs one `ResponseDiagnostics` line: status, the allowlisted headers (`retry-after`, `request-id`, `x-should-retry`, `anthropic-ratelimit-*`) and the body's error type and message, capped at 200 characters. The quiet pace's start and end, and stopped reset checks, get a line each; bookings timed for a reset in between don't (`pollsSlowed` still tracks whether the booking is past the chosen interval, for the Get Claude Usage age rule). Refreshes skipped for the popover debounce or a 429 cooldown say so; skips while the displays sleep don't, since the Power entries already show it.

To see app events next to the system's own: `/usr/bin/log show --predicate 'subsystem == "com.shyowlstudios.ClaudeUsage" OR process == "security"'` (zsh's `log` builtin shadows `/usr/bin/log`). A unit-test host logs to a scratch file instead.

## Tests

The unit tests run inside the app (`TEST_HOST`). `LaunchContext.isUnitTestHost` makes the launch code skip single-instance enforcement (which would quit the installed copy), preference migrations, the cache cleanup, onboarding and polling. Tests must use throwaway `UserDefaults` suites (`TestDefaults.make()`), never `.standard`, which is the real app's preferences domain.

`ManualScheduler` runs booked work only when a test asks, and its cancel only marks an item, so it can't show what cancelling a booking does to work already running. Tests about task cancellation run the store on `FastLiveScheduler` (the live scheduler with delays shrunk 1000×), and a fake for a network call fails in a cancelled task, as URLSession does (`FakeResetsFetcher`). The self-cancelling refresh of PR #17 went unnoticed for this reason.

```bash
xcodebuild -project ClaudeUsage.xcodeproj -scheme ClaudeUsage -configuration Debug -destination 'platform=macOS' test
```

## Build Verification

**After every batch of code changes, rebuild the project to verify it compiles:**

```bash
xcodebuild -project ClaudeUsage.xcodeproj -scheme ClaudeUsage -configuration Release build 2>&1 | tail -3
```

The last line must read `** BUILD SUCCEEDED **`. If it does not, fix all errors before proceeding.

## Build, Archive & Deploy

Once all changes in a batch are complete and the build succeeds, **ask the user** whether they would like to build and archive the app, then install it to `~/Applications`. If the user confirms the build, also ask whether they would like to commit and push the changes to the remote.

If the user confirms, run:

```bash
scripts/deploy.sh
```

It clean-builds Release into `./build` (`-derivedDataPath build`, so the DerivedData hash doesn't matter), quits the running app, replaces `~/Applications/Menu Bar Usage for Claude.app` and relaunches it. `scripts/deploy.sh --build-only` stops after the build.
