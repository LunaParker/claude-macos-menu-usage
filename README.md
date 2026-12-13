# Menu Bar Usage for Claude

A native macOS menu bar app that tracks your Claude Code usage quotas, for Claude Pro, Max and Ultra subscribers. It shows the same progress bars as Claude Desktop (*Current Session* where your plan has one, *Weekly Limit*, and *Fable* on Max and Ultra plans), so you can check them without opening Claude Desktop or running `claude /status` in a terminal. The bars refresh in the background every 5 to 15 minutes, and the menu bar icon can show a quota's percentage next to it.

Built with SwiftUI, `MenuBarExtra`, and Observation for macOS 26+.

![Screenshot of the Menu Bar Usage for Claude popover showing a Current Session bar at 17 percent with 4 hours until reset and a Weekly Limit bar at 2 percent with 8 hours until reset. The macOS menu bar above it shows the app's gauge icon displaying 17 percent.](docs/screenshot.png)

> **Disclaimer.** This project is not affiliated with or endorsed by Anthropic. It reads from an undocumented community-discovered endpoint (`/api/oauth/usage`) that Claude Code itself uses for its status line, authenticated with the OAuth token that the `claude` CLI already stored in your login keychain. The endpoint is not a stable public API and may change or be removed at any time.

## Features

- **Live quota bars** that mirror Claude Desktop:
  - **Current Session**: the 5-hour rolling window (Pro and Max; the Ultra accounts tested so far have none, so the bar appears only when the API reports a session)
  - **Weekly Limit**: the 7-day rolling all-models window
  - **Fable**: the model-scoped 7-day window (Max and Ultra plans; the bar appears whenever the API reports a model-scoped weekly limit and is titled by the API, so it follows any future rename)
- **Pace marker**: a tick on each bar shows how much of its window has passed, and the caption says "On pace" or when you'd hit 100% at your current rate, so a mid-week 50% reads as fine or as a warning. Optional: turn it off under General → Popover.
- **Limit resets**: when Anthropic has given you limit resets, a row under the bars shows how many you have and when the next one expires, and while a bar is at 100% and a reset can clear it, a card under that bar takes the row's place. The app only shows resets and never uses one: the row and card link to [claude.ai/settings/usage](https://claude.ai/settings/usage), where you use them. Optional notifications tell you when a reset can clear a limit you've hit or is three days from expiring (both on by default), and when you get a new one (off by default).
- **Read-only Extra Usage card**: appears automatically when you enable Extra Usage at [claude.ai/settings/usage](https://claude.ai/settings/usage). Shows used vs. monthly cap, credits remaining, and a link back to the web UI for management.
- **Menu bar gauge icon** with an SF Symbol that tints itself based on peak utilisation (0% / 33% / 67% / 100%), plus an optional percentage next to it for the quota you pick: the highest, the session, the weekly limit or the Fable limit. The choices follow your plan, and a pick your plan doesn't have shows the highest quota instead. While any quota is used up, the menu bar counts down to its reset instead ("↻ 1:12").
- **Usage alerts**: optional notifications at 50%, 75% and 90% of the session, the weekly limit and the Fable weekly limit (each where your plan has it), each at most once per window per quota (even across relaunches) and saying when that quota resets, plus an optional alert when a quota that hit 100% resets.
- **Shortcuts, Spotlight and Siri**: "Get Claude Usage" returns the session, weekly and Fable percentages your plan has, with their reset times (and Extra Usage when enabled) as a value whose details Shortcuts can pull apart; "Refresh Claude Usage" fetches first. "Check my Claude usage" works from Spotlight and Siri without building a shortcut.
- **Claude service status**: an optional row in the popover summarising [status.claude.com](https://status.claude.com) for the services you pick (claude.ai and Claude Code by default), with links to active incidents.
- **Outages, token expiry and sleep**: a network blip keeps the last bars on screen with a note saying why they may be stale, and the app retries within 30 seconds. When Claude Code's token expires, the app has Claude Code refresh it in the background, and only tells you if that doesn't work. Polling pauses while your displays sleep, so the app doesn't wake the network overnight. While your usage isn't changing, polls slow to every 15 minutes, and return to your chosen interval when it moves or you open the popover.
- **Tabbed Settings window** (`General`, `Notifications`, `Developer`):
  - Launch at login (via `SMAppService.mainApp`), which quota the menu bar shows, the pace marker, whether the popover shows limit resets (always, from 75% used, at the limit or never), the refresh interval (a slider over 5, 10 and 15 minutes, default 5; opening the popover restarts the countdown), service-status options, the browser web links open in, and Run Setup Again
  - Usage alert thresholds, which quotas they watch, limit reset alerts, and notification permission
  - Live diagnostic counters, store state, token-refresh state, the Keychain read method, Copy Last Response (the raw usage JSON), Force Refresh, a test notification, a simulated outage, a simulated limit reset and a factory reset
- **Diagnostic log**: a window of timestamped Keychain, API, refresh, status and sleep/wake events, also written to `~/Library/Logs/ClaudeUsage/diagnostic.log` and the unified log (subsystem `com.shyowlstudios.ClaudeUsage`).
- **First-run setup**: a Welcome page that explains what the app does before the first Keychain access, then a few optional questions with live previews: what the menu bar shows, which usage alerts you want, whether to show Claude's service status (and for which services), how often to refresh, and launch at login. Run it again any time from Settings.
- **Live rate-limit countdown**: when the endpoint responds with HTTP 429, the popover shows a real-time "Retrying in 4m 23s" countdown ("1h 00m" once it's an hour or more). A `Retry-After` under a minute is raised to 60 seconds, a missing or zero one means five minutes, and each 429 in a row doubles the wait, up to an hour. Before cooling down, the app re-reads the Keychain and retries once if Claude Code has just replaced its token.

## Authentication

The app reuses the OAuth credentials that the `claude` CLI already wrote to your login keychain. It doesn't ask you to sign in again, needs no API key and stores no credentials of its own.

- **Keychain item.** `kSecClassGenericPassword` with service name `Claude Code-credentials`, created by Claude Code when you first run `claude` → `/login`. The data is a JSON blob containing an OAuth access token, refresh token, expiry, scopes, and subscription tier. The app reads it via `/usr/bin/security find-generic-password`. This binary is already on the keychain item's ACL, so reads succeed silently without triggering a macOS Keychain access prompt. Falls back to `SecItemCopyMatching` (which may prompt) if the CLI approach fails. If the Keychain item is missing entirely, the app reads `~/.claude/.credentials.json`, where Claude Code keeps the same credentials whenever it can't write to the Keychain.
- **Endpoint.** `GET https://api.anthropic.com/api/oauth/usage`, with headers `Authorization: Bearer <accessToken>` and `anthropic-beta: oauth-2025-04-20`. Returns the session and weekly utilisation windows, a generalised `limits` array (the only source of the model-scoped Fable quota), and the Extra Usage state. This is the same endpoint the `claude` CLI's status line hits. Requests go through an ephemeral session with no URL cache, so neither the token nor the responses are written to disk.
- **Limit resets.** The app checks for resets with a second request to the same endpoint, `GET /api/oauth/usage?cedar_ember=1&skip_spend=1`: once an hour, or five minutes after the last check when a bar has dropped, moved to a new window or reached 100%. Anthropic only fills in resets for Claude Code, so this request identifies itself as Claude Code, with `x-app: cli` and a User-Agent that starts `claude-cli/<installed version>`. The app reads that version from Claude Code's install on disk and sends nothing if it can't find one. It never calls the endpoint that uses a reset. If you set the popover to never show resets and switch off all three reset alerts, the app stops sending this request.
- **Token refresh.** When the access token expires, the app runs `claude mcp list` in the background, which makes Claude Code refresh its own token and write the new one to the Keychain. It launches `claude` directly when it can find it, falling back to your login shell. It runs it in a private, empty folder, never in a shared one like `/tmp`.
- **Sandbox.** Disabled because the app needs to launch `/usr/bin/security` to read keychain items created by Claude Code, and sandboxed apps cannot spawn arbitrary processes. As such, this app can't be published to the App Store.
- **Privacy.** The app has no analytics, telemetry or remote logging. Its network requests go to `api.anthropic.com` over HTTPS, plus `status.claude.com` when the service-status row is turned on, and the OAuth token is sent only to `api.anthropic.com`.

## Project structure

```
ClaudeUsage/
├── ClaudeUsage.xcodeproj/              # Xcode project
├── ClaudeUsage/                        # App sources (PBXFileSystemSynchronizedRootGroup)
│   ├── MenuBarUsageForClaudeApp.swift  # @main, scenes, launch-time setup
│   ├── UsageStore.swift                # Polling, fetch outcomes, background-refresh state machine
│   ├── UsageState.swift                # Failures, what the popover shows, refresh phases and policy
│   ├── UsageAPI.swift                  # /api/oauth/usage client and wire format
│   ├── LimitResetsAPI.swift            # Limit resets request and wire format
│   ├── UsageSnapshot.swift             # Display model and builder
│   ├── UsagePace.swift                 # Elapsed window share and projection per bar
│   ├── HTTPClient.swift                # Ephemeral session, Retry-After, 429 policy
│   ├── KeychainCredentials.swift       # Credential reads (security CLI, Security framework, file)
│   ├── ClaudeCLI.swift                 # Finding and launching `claude` for token refreshes
│   ├── ThresholdTracker.swift          # Alert decisions for one quota's window
│   ├── UsageAlerts.swift               # One tracker per quota, alert wording
│   ├── LimitResets.swift               # Which resets show, and the popover's wording
│   ├── ResetAlerts.swift               # Limit reset notifications
│   ├── NotificationManager.swift       # macOS notifications
│   ├── StatusStore.swift               # status.claude.com
│   ├── DiagnosticLog*.swift            # Diagnostic log and its window
│   ├── UsagePopoverView.swift          # Menu bar popover
│   ├── SettingsView.swift              # Settings window
│   └── …                               # Setup window and pages, menu bar label, settings keys, helpers
├── ClaudeUsageTests/                   # Swift Testing suites
└── scripts/deploy.sh                   # Release build, install to ~/Applications, relaunch
```

### Architecture notes

- **`UsageStore`** is the single source of truth, an `@Observable @MainActor` class that owns the background poll task, the fetch and background-refresh state, and the diagnostic counters. Views observe it via `@Environment(UsageStore.self)`. It takes its collaborators (credential source, fetcher, refresher, notifier, scheduler, display state, clock) as injected dependencies, so the tests drive it with fakes.
- **`MenuBarLabel.task`** is the only place the app starts polling. If onboarding hasn't been completed, it opens the `OnboardingWindowView` instead of touching the Keychain, so the very first credential read happens only after the user clicks Continue.
- **One refresh path**: the background loop, popover opens (debounced 60 s), manual refreshes, quick retries, post-refresh checks and display wakes all go through `refresh(trigger:)`, which guards against re-entrancy, display sleep, the debounce and the 429 cooldown.
- **Scenes**: the app declares four SwiftUI scenes: `MenuBarExtra` for the menu bar popover, `Window`s for the onboarding flow and the diagnostic log, and `Settings` for the preferences window.

## Build

### Requirements

- macOS 26 (Tahoe) or later, with a deployment target of `MACOSX_DEPLOYMENT_TARGET = 26.4`
- Xcode 26.4 or later
- Claude Code installed and signed in:
  ```sh
  # Install (pick one)
  curl -fsSL https://claude.ai/install.sh | bash
  # or
  brew install --cask claude-code

  # Sign in
  claude
  # then type /login and follow the OAuth flow
  ```

### Building

1. Open `ClaudeUsage.xcodeproj` in Xcode.
2. Select the `ClaudeUsage` scheme and *My Mac* as the run destination.
3. **Product → Run** (⌘R), or **Product → Build** (⌘B) followed by launching `Menu Bar Usage for Claude.app` from the Products group.

On first launch after a build:

1. The Welcome window appears explaining what the app does.
2. Click **Continue**.
3. The bars populate and the menu bar icon updates.

### Production deployment

For day-to-day use outside of Xcode, copy the built **`Menu Bar Usage for Claude.app`** into `/Applications` (or `~/Applications`), then launch it from there. This matters for the **Launch at login** feature: `SMAppService.mainApp` registers the current bundle path with LaunchServices, so registering from a DerivedData location causes `.notFound` errors on next login. `scripts/deploy.sh` does the whole round trip: it builds Release into `./build`, quits the running copy, replaces `~/Applications/Menu Bar Usage for Claude.app` and relaunches it.

### Tests

```sh
xcodebuild -project ClaudeUsage.xcodeproj -scheme ClaudeUsage -configuration Debug -destination 'platform=macOS' test
```

The tests are hosted in the app, which recognises the test run and skips its launch side effects, so running them leaves an installed copy alone.

## Alternatives

- **[Notch Pilot](https://github.com/devmegablaster/Notch-Pilot)**: a macOS app that displays Claude Code usage in the Dynamic Island / notch area. Notch Pilot also reads from the same undocumented usage endpoint and inspired our `/usr/bin/security`-based keychain reading approach, which avoids the macOS Keychain access prompt entirely.

## License

MIT. See [LICENSE.md](LICENSE.md).
