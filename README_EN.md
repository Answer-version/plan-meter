# PlanMeter

[中文](README.md) | **English**

> A native macOS menu bar **AI Plan Quota Dashboard** — track real subscription tiers, remaining quotas, burn pace, and reset countdowns for **Claude**, **Codex**, **Gemini (App & CLI)**, and **Antigravity** in one lightweight popover.

![macOS 13+](https://img.shields.io/badge/macOS-13.0%2B-000000?logo=apple)
![Swift 5.9](https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)
![Local Only](https://img.shields.io/badge/Privacy-100%25%20Local-10A37F)

<p align="center">
  <img src="docs/preview.png" alt="PlanMeter preview" width="380" />
</p>

---

## Features

- **Real Subscription Tiers**: Reads your actual plan directly from vendor account endpoints (`Max 20x`, `Pro`, `Plus`, `Business`, `Google AI Pro`, `Free`) instead of estimating from token spend.
- **Time-Pace Overlay & Burn Delta**:
  - Usage bars shift color at 75% / 90%;
  - A subtle underlay + high-contrast marker shows elapsed window time, paired with a pace badge (fast / spare / steady) so you immediately know if you are burning faster than the clock.
- **Reset Countdown + Exact Local Clock**: Displays both countdown and local reset time (`2h 14m · 19:15`), and automatically refreshes the provider right after a window resets.
- **Customizable Menu Bar (Notch-Friendly)**:
  - **Mini Bars** (~26pt wide template icon showing all enabled providers' remaining quota bars at a glance);
  - **Lowest Remaining**, **Pinned Provider**, or **Icon Only**;
  - Switch between **Remaining %** and **Used %**, optional short provider tag (`CL 58%`), dynamic gauge icon, and multi-vendor hover tooltip.
- **Global Hotkey (`⌥⌘P`)**: Toggle the popover from anywhere via Carbon `RegisterEventHotKey` (zero Accessibility permissions required).
- **Smart Alerts**: Optional macOS notifications when usage crosses your warning threshold (80%–95%) or when an exhausted window resets and recovers.
- **Per-Provider Refresh & 429 Backoff**: Refresh individual cards without triggering rate limits on healthy providers; respects `Retry-After` headers on HTTP 429.
- **Bilingual UI (EN / 中文) & Auto Update Check**: Automatically follows your macOS language with live manual switching in Settings; quietly checks GitHub Releases every 24h with one-click manual check.
- **Low-Power Native Architecture**: Pure Swift + SwiftUI + AppKit with zero 1-second background polling, sleep/wake & network-recovery refresh, native Launch at Login (`SMAppService`), compact view mode, and click-outside auto-dismiss.

---

## Quick Install

### Option 1: Homebrew Cask (Recommended)

```bash
brew install --cask --no-quarantine Answer-version/tap/planmeter
```

To upgrade later:

```bash
brew upgrade --cask Answer-version/tap/planmeter
```

### Option 2: Prebuilt Universal Binary

Download `PlanMeter-v*-macos-universal.zip` (Apple Silicon + Intel) from [GitHub Releases](https://github.com/Answer-version/plan-meter/releases) and move `PlanMeter.app` into `/Applications`.

### Option 3: Build from Source

Requires macOS 13.0+ and Xcode Command Line Tools (`xcode-select --install`):

```bash
git clone https://github.com/Answer-version/plan-meter.git
cd plan-meter
make install
```

> Because builds are ad-hoc signed, if Gatekeeper blocks the first launch, right-click `PlanMeter.app` → **Open**, or run:
> ```bash
> xattr -dr com.apple.quarantine /Applications/PlanMeter.app
> ```

---

## Data Sources & Privacy

PlanMeter has **no backend, no telemetry, and no third-party analytics**. Requests go directly to each vendor's own domain:

| Provider | Credentials | Endpoint |
|---|---|---|
| **Claude** | `~/.claude/.credentials.json` or Keychain `Claude Code-credentials` | `api.anthropic.com/api/oauth/usage` |
| **Codex** | `~/.codex/auth.json` (`CODEX_HOME` supported) | `chatgpt.com/backend-api/wham/usage` (fallback: local `codex app-server`) |
| **Gemini** | **Gemini App**: built-in WebKit login for `gemini.google.com/usage` (or manual cookie)<br>**Gemini CLI**: `~/.gemini/oauth_creds.json` | `gemini.google.com/_/BardChatUi/graphql/.../executeQuery`<br>`cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota` |
| **Antigravity** | Keychain `gemini` / `antigravity` | `daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary` |

- Access tokens stay strictly in memory (never logged, never uploaded, never written to `UserDefaults`).
- Keychain reads use `/usr/bin/security` with a 5-second timeout and concurrent pipe draining so dialogs never freeze the app.

---

## Shortcuts

- `⌥⌘P`: Global hotkey to show / hide PlanMeter (toggleable in Settings)
- `⌘R`: Refresh all enabled providers (when popover is focused)
- `⌘,`: Open / close Settings
- `Esc`: Exit Settings or dismiss popover
- Click anywhere outside or switch apps (`⌘Tab`): Auto-dismiss popover

---

## Development

```bash
make build     # Compile and assemble build/PlanMeter.app
make run       # Build and launch
make test      # Compile and run standalone smoke tests
make install   # Build, install to /Applications, and relaunch
./scripts/probe.sh [claude|codex|gemini|antigravity]
```

## Acknowledgments & License

Vendor API integration patterns were inspired by open-source MIT projects including `steipete/CodexBar`, `momenbuilds/throttle`, `clampist/ai-usage`, and `ninedter/llm-usage-tracker`. PlanMeter is an independent native implementation.

Licensed under the [MIT License](LICENSE).
