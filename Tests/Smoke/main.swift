import Foundation

// Standalone smoke tests. They live outside XCTest because this machine's
// Command Line Tools cannot link SwiftPM/XCTest test bundles reliably.
// Run with: make test

var failures = 0
L10n.language = .zhHans

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        failures += 1
    }
}

func approx(_ value: Double, _ expected: Double, _ tolerance: Double = 0.001) -> Bool {
    abs(value - expected) <= tolerance
}

// MARK: - Claude

let claudeJSON: [String: Any] = [
    "five_hour": ["utilization": 12.5, "resets_at": "2026-12-07T18:00:00Z"],
    "seven_day": ["utilization": 45, "resets_at": "2026-12-11T12:00:00Z"],
    "seven_day_opus": ["utilization": 30, "resets_at": "2026-12-11T12:00:00Z"],
    "limits": [[
        "kind": "weekly_scoped",
        "percent": 75,
        "resets_at": "2026-12-11T12:00:00Z",
        "scope": ["model": ["display_name": "Fable"]],
    ]],
    "extra_usage": [
        "is_enabled": true,
        "utilization": 92,
        "spent_usd": 3.2,
        "limit_usd": 20,
        "resets_at": "2027-01-01T00:00:00Z",
    ],
]
let claudeWindows = ClaudeProvider.parseWindows(claudeJSON)
check(claudeWindows.count == 5, "Claude window count includes co-existing seven_day_opus")
check(claudeWindows[0].label == "5 小时窗口", "Claude 5h label")
check(approx(claudeWindows[0].usedPercent, 12.5), "Claude 5h percent")
check(claudeWindows[0].windowMinutes == 300, "Claude 5h minutes")
check(claudeWindows[1].label == "每周额度", "Claude weekly label")
check(claudeWindows[2].label == "Fable 每周", "Claude scoped label")
check(claudeWindows[3].label == "Opus 每周", "Claude legacy opus alongside seven_day")
check(claudeWindows[4].note == "$3.20 / $20.00", "Claude extra usage note")
check(claudeWindows[4].countsTowardSummary == false, "Claude extra usage excluded from summary")
check(Format.claudePlan(subscriptionType: "max", rateLimitTier: "default_claude_max_20x") == "Max 20x",
      "Claude Max 20x plan")
check(Format.claudePlan(subscriptionType: "pro", rateLimitTier: nil) == "Pro", "Claude Pro plan")

let claudeDisabledExtra: [String: Any] = [
    "five_hour": ["utilization": 20],
    "extra_usage": ["is_enabled": false, "utilization": 0],
]
check(ClaudeProvider.parseWindows(claudeDisabledExtra).count == 1, "Disabled Claude extra_usage skipped")

// MARK: - Codex

let codexJSON: [String: Any] = [
    "plan_type": "plus",
    "rate_limit": [
        "primary_window": [
            "used_percent": 22,
            "reset_at": 1_797_000_000,
            "limit_window_seconds": 18_000,
        ],
        "secondary_window": [
            "used_percent": 61,
            "reset_at": 1_797_500_000,
            "limit_window_seconds": 604_800,
        ],
    ],
    "rate_limit_reset_credits": ["available_count": 2],
    "additional_rate_limits": [[
        "limit_name": "Spark",
        "rate_limit": [
            "primary_window": ["used_percent": 15, "limit_window_seconds": 18_000],
        ],
    ]],
]
let codex = CodexProvider.parseUsage(codexJSON)
check(codex.planType == "plus", "Codex plan type")
check(codex.windows.count == 3, "Codex window count with additional limit")
check(codex.windows[0].label == "5 小时窗口", "Codex 5h label")
check(codex.windows[0].windowMinutes == 300, "Codex 5h minutes")
check(codex.windows[1].label == "每周额度", "Codex weekly label")
check(codex.windows[1].note == "可用重置券 ×2", "Codex reset credits stays on secondary window")
check(codex.windows[2].note == nil, "Codex additional window note unaffected")
check(Format.codexPlan("plus") == "Plus", "Codex Plus plan")

// MARK: - Gemini

let geminiJSON: [String: Any] = [
    "buckets": [
        ["modelId": "gemini-3-pro-preview", "tokenType": "REQUESTS", "remainingFraction": 0.72,
         "resetTime": "2026-12-08T00:00:00Z"],
        ["modelId": "gemini-3-pro-preview", "tokenType": "INPUT_TOKENS", "remainingFraction": 0.40,
         "resetTime": "2026-12-08T00:00:00Z"],
        ["modelId": "gemini-2.5-flash", "remainingFraction": 0.9, "resetTime": "2026-12-08T00:00:00Z"],
        ["modelId": "gemini-2.5-flash-lite", "remainingFraction": 0.95, "resetTime": "2026-12-08T00:00:00Z"],
    ],
]
let geminiWindows = GeminiProvider.parseQuota(geminiJSON)
check(geminiWindows.map(\.label) == ["Pro（每日）", "Flash（每日）", "Flash Lite（每日）"], "Gemini family order")
check(approx(geminiWindows[0].usedPercent, 60), "Gemini Pro uses lowest bucket")
check(geminiWindows[0].windowMinutes == 1440, "Gemini daily window")

// MARK: - Gemini App (gemini.google.com/usage)

let geminiWebRaw = """
)]}'
[
  {
    "data": {
      "viewer": {
        "rpcs": {
          "getUsageInfo": {
            "subscriptionTier": "TIER1",
            "pools": [
              {
                "poolType": "GXU_FIVE_HOURLY",
                "percentageUsed": 0.34,
                "gxu": { "windowRefreshesAt": "2026-12-07T20:30:00Z" }
              },
              {
                "poolType": "GXU_WEEKLY",
                "percentageUsed": 0.125,
                "gxu": { "windowRefreshesAt": "2026-12-14T00:00:00Z" }
              }
            ]
          }
        }
      }
    }
  }
]
"""
if case let .ok(plan, appWindows) = GeminiAppClient.parseWebUsageResponse(Data(geminiWebRaw.utf8)) {
    check(plan == "Google AI Pro", "Gemini App tier TIER1 -> Google AI Pro")
    check(appWindows.count == 2, "Gemini App 2 windows")
    check(appWindows[0].label == "5 小时窗口" && approx(appWindows[0].usedPercent, 34), "Gemini App 5h")
    check(appWindows[0].windowMinutes == 300, "Gemini App 5h minutes")
    check(appWindows[1].label == "每周额度" && approx(appWindows[1].usedPercent, 12.5), "Gemini App weekly")
    check(appWindows[1].windowMinutes == 10_080, "Gemini App weekly minutes")
} else {
    check(false, "Gemini App valid payload should parse as .ok")
}

let geminiWebNextAccount = """
)]}'
[{"data":{"viewer":{"if_can_see_usage_limits":{"rpcs":{"getUsageInfo":null}}}},"errors":[{"path":["viewer","if_can_see_usage_limits","rpcs","getUsageInfo"],"extensions":{"status":{"code":7}}}]}]
"""
check(GeminiAppClient.parseWebUsageResponse(Data(geminiWebNextAccount.utf8)) == .tryNextAccount,
      "Gemini App gRPC code 7 under nested path triggers next /u/N account")

let geminiWebNewNested = """
)]}'
[{"data":{"viewer":{"status":{"accountAttributes":{"isTier1ConsumerAccount":true}},"if_can_see_usage_limits":{"rpcs":{"getUsageInfo":{"pools":[{"poolType":"GXU_FIVE_HOURLY","percentageUsed":0.25,"gxu":{"windowRefreshesAt":"2026-12-08T20:00:00Z"}}]}}}}}}]
"""
if case let .ok(plan, nestedWindows) = GeminiAppClient.parseWebUsageResponse(Data(geminiWebNewNested.utf8)) {
    check(plan == "Google AI Pro" && nestedWindows.count == 1 && approx(nestedWindows[0].usedPercent, 25),
          "Gemini App new nested if_can_see_usage_limits schema parses cleanly")
} else {
    check(false, "Gemini App new nested schema should parse as .ok")
}

let geminiWebUnauth = """
[{"data":{"viewer":{"status":{"rejectionReason":"UNAUTHENTICATED"}}}}]
"""
check(GeminiAppClient.parseWebUsageResponse(Data(geminiWebUnauth.utf8)) == .signedOut,
      "Gemini App rejectionReason UNAUTHENTICATED maps to signedOut")

let geminiWebStaleSig = """
[{"data":null,"errors":[{"message":"field does not exist: ViewerRpcs.getUserStatus","errorType":"VALIDATION_ERROR","extensions":{"status":{"code":3}}}]}]
"""
if case .staleSignature = GeminiAppClient.parseWebUsageResponse(Data(geminiWebStaleSig.utf8)) {
    check(true, "Gemini App VALIDATION_ERROR maps to staleSignature")
} else {
    check(false, "Gemini App VALIDATION_ERROR should map to staleSignature")
}

let sampleChunkJS = #"h={kind:`PreloadableConcreteRequest`,params:{id:`2/5lDNmBrHIZkSoin7wYb4bP/STTnKMgWgTsrorauoKeg=`,metadata:{},name:`UsagePageQuery`,operationKind:`query`}}"#
check(GeminiAppClient.extractUsagePageQuerySignature(from: sampleChunkJS) == "2/5lDNmBrHIZkSoin7wYb4bP/STTnKMgWgTsrorauoKeg=",
      "Gemini App extracts UsagePageQuery signature from JS bundle")

check(GeminiAppClient.parseWebUsageResponse(Data("<!doctype html><html></html>".utf8)) == .signedOut,
      "Gemini App HTML response treated as signedOut")
check(GeminiWebCredentials.normalizeCookieHeader("Cookie: SID=abc; __Secure-1PSID=xyz\n") == "SID=abc; __Secure-1PSID=xyz",
      "Gemini manual cookie normalization")

// MARK: - Antigravity

let antigravityJSON: [String: Any] = [
    "response": [
        "groups": [
            [
                "displayName": "Gemini Models",
                "buckets": [
                    ["bucketId": "gemini-weekly", "displayName": "Weekly", "remainingFraction": 0.25,
                     "resetTime": "2026-12-12T00:00:00Z", "window": "weekly"],
                    ["bucketId": "gemini-5h", "displayName": "5-hour", "remainingFraction": 0.8,
                     "resetTime": "2026-12-07T20:00:00Z", "window": "5h"],
                ],
            ],
            [
                "displayName": "Claude and GPT Models",
                "buckets": [[
                    "bucketId": "claude-weekly", "displayName": "Weekly",
                    "remaining": ["remainingFraction": 0.5],
                    "resetTime": "2026-12-12T00:00:00Z", "window": "weekly",
                ]],
            ],
        ],
    ],
]
let antigravityWindows = AntigravityProvider.parseQuotaSummary(antigravityJSON)
check(antigravityWindows.count == 3, "Antigravity window count")
check(antigravityWindows[0].label == "Gemini · 5 小时", "Antigravity session label")
check(approx(antigravityWindows[0].usedPercent, 20), "Antigravity session percent")
check(antigravityWindows[1].label == "Gemini · 每周", "Antigravity weekly label")
check(approx(antigravityWindows[1].usedPercent, 75), "Antigravity weekly percent")
check(antigravityWindows[2].label == "Claude/GPT · 每周", "Antigravity Claude/GPT label")
check(Format.antigravityPlan("Antigravity Pro") == "Pro", "Antigravity plan normalization")

// MARK: - Time pace

let reset = Date(timeIntervalSince1970: 1_800_000_000)
let window = QuotaWindow(
    id: "w", label: "5 小时", usedPercent: 50, windowMinutes: 300, resetsAt: reset)
check(window.startsAt() == reset.addingTimeInterval(-18_000), "window startsAt")
check(approx(window.elapsedFraction(now: window.startsAt()!.addingTimeInterval(9_000))!, 0.5),
      "elapsed fraction halfway")
check(window.elapsedFraction(now: reset.addingTimeInterval(100)) == 1, "elapsed clamps at 1")

// MARK: - Formatting

check(Format.resetCountdown(seconds: 0) == "即将重置", "countdown now")
check(Format.resetCountdown(seconds: 30) == "不到 1 分钟后重置", "countdown under a minute")
check(Format.resetCountdown(seconds: 2 * 3600 + 14 * 60) == "2 小时 14 分后重置", "countdown hours")
check(Format.resetCountdown(seconds: 3 * 86400 + 2 * 3600) == "3 天 2 小时后重置", "countdown days")
check(Format.compactCountdown(seconds: 2 * 3600 + 14 * 60) == "2h 14m", "compact countdown")

let snapshot = ProviderSnapshot(
    id: .claude,
    state: .ok,
    windows: [
        QuotaWindow(id: "a", label: "a", usedPercent: 20),
        QuotaWindow(id: "b", label: "b", usedPercent: 74.6),
        QuotaWindow(id: "extra", label: "extra", usedPercent: 99, countsTowardSummary: false),
    ])
check(snapshot.lowestRemainingPercent == 25, "lowest remaining percent ignores non-summary windows")

let expiredNow = Date(timeIntervalSince1970: 1_800_000_000)
let expiredSnap = ProviderSnapshot(
    id: .claude,
    state: .ok,
    windows: [
        QuotaWindow(id: "old", label: "old", usedPercent: 95, resetsAt: expiredNow.addingTimeInterval(-60)),
        QuotaWindow(id: "active", label: "active", usedPercent: 30, resetsAt: expiredNow.addingTimeInterval(3600)),
    ])
check(expiredSnap.lowestRemainingPercent(now: expiredNow) == 70, "lowest remaining skips expired window")

// MARK: - Menu bar formatting & pace & HTTP Retry-After

let codexSnap = ProviderSnapshot(
    id: .codex,
    state: .ok,
    windows: [QuotaWindow(id: "p", label: "5h", usedPercent: 22, resetsAt: expiredNow.addingTimeInterval(3600))])
let mbLowest = MenuBarFormatter.readout(
    snapshots: [expiredSnap, codexSnap],
    enabledProviders: [.claude, .codex],
    mode: .lowest,
    pinnedProvider: .codex,
    metric: .remaining,
    showProviderTag: true,
    now: expiredNow)
check(mbLowest.text == "CL 70%", "menu bar lowest with tag")
check(mbLowest.remainingPercent == 70, "menu bar lowest remaining")

let mbLowestFiltered = MenuBarFormatter.readout(
    snapshots: [expiredSnap, codexSnap],
    enabledProviders: [.claude, .codex],
    mode: .lowest,
    pinnedProvider: .claude,
    includedProviders: [.codex],
    metric: .remaining,
    showProviderTag: true,
    now: expiredNow)
check(mbLowestFiltered.text == "CX 78%", "menu bar lowest respects includedProviders filter")

let agSnap = ProviderSnapshot(
    id: .antigravity,
    state: .ok,
    windows: [
        QuotaWindow(id: "ag-0", label: "Gemini · 5 小时", usedPercent: 34, resetsAt: expiredNow.addingTimeInterval(3600), group: "gemini"),
        QuotaWindow(id: "ag-1", label: "Claude/GPT · 每周", usedPercent: 100, resetsAt: expiredNow.addingTimeInterval(86400), group: "claude_gpt"),
    ])
let agGeminiOnly = MenuBarFormatter.readout(
    snapshots: [agSnap],
    enabledProviders: [.antigravity],
    mode: .pinned,
    pinnedProvider: .antigravity,
    antigravityScope: .gemini,
    metric: .remaining,
    showProviderTag: true,
    now: expiredNow)
check(agGeminiOnly.text == "AG 66%", "antigravityScope .gemini excludes exhausted Claude/GPT pool")

let agAll = MenuBarFormatter.readout(
    snapshots: [agSnap],
    enabledProviders: [.antigravity],
    mode: .pinned,
    pinnedProvider: .antigravity,
    antigravityScope: .all,
    metric: .remaining,
    showProviderTag: true,
    now: expiredNow)
check(agAll.text == "AG 0%", "antigravityScope .all takes lowest across both pools")

// MARK: - Full menu bar combination matrix

let matrixSnaps = [expiredSnap, codexSnap, agSnap] // claude=70% left, codex=78% left, ag(gemini=66% left, claude=0% left), gemini=missing
let allEnabled = Set(ProviderID.allCases)

// 1. Pinned provider with missing data shows placeholder instead of nil
let pinnedMissingTag = MenuBarFormatter.readout(
    snapshots: matrixSnaps,
    enabledProviders: allEnabled,
    mode: .pinned,
    pinnedProvider: .gemini,
    metric: .remaining,
    showProviderTag: true,
    now: expiredNow)
check(pinnedMissingTag.text == "GM --" && pinnedMissingTag.hasIssue, "pinned missing provider with tag shows GM --")

let pinnedMissingNoTag = MenuBarFormatter.readout(
    snapshots: matrixSnaps,
    enabledProviders: allEnabled,
    mode: .pinned,
    pinnedProvider: .gemini,
    metric: .used,
    showProviderTag: false,
    now: expiredNow)
check(pinnedMissingNoTag.text == "--", "pinned missing provider without tag shows --")

// 2. Lowest + antigravityScope .gemini + metric .used
let lowestAgGeminiUsed = MenuBarFormatter.readout(
    snapshots: matrixSnaps,
    enabledProviders: allEnabled,
    mode: .lowest,
    pinnedProvider: .claude,
    includedProviders: [.claude, .codex, .antigravity],
    antigravityScope: .gemini,
    metric: .used,
    showProviderTag: true,
    now: expiredNow)
check(lowestAgGeminiUsed.text == "AG 34%" && lowestAgGeminiUsed.remainingPercent == 66,
      "lowest + AG gemini scope + used metric picks AG 34%")

// 3. Lowest excluding AG picks Claude (70% left / 30% used)
let lowestNoAg = MenuBarFormatter.readout(
    snapshots: matrixSnaps,
    enabledProviders: allEnabled,
    mode: .lowest,
    pinnedProvider: .claude,
    includedProviders: [.claude, .codex],
    antigravityScope: .all,
    metric: .remaining,
    showProviderTag: false,
    now: expiredNow)
check(lowestNoAg.text == "70%" && lowestNoAg.remainingPercent == 70, "lowest excluding AG picks 70%")

// 4. Lowest where all included providers have no data shows "--"
let lowestOnlyMissing = MenuBarFormatter.readout(
    snapshots: matrixSnaps,
    enabledProviders: allEnabled,
    mode: .lowest,
    pinnedProvider: .claude,
    includedProviders: [.gemini],
    metric: .remaining,
    showProviderTag: true,
    now: expiredNow)
check(lowestOnlyMissing.text == "--", "lowest with only missing provider shows --")

// 5. MiniBars respects includedProviders and antigravityScope
let miniFiltered = MenuBarFormatter.readout(
    snapshots: matrixSnaps,
    enabledProviders: allEnabled,
    providerOrder: [.antigravity, .codex, .claude, .gemini],
    mode: .miniBars,
    pinnedProvider: .claude,
    includedProviders: [.antigravity, .codex],
    antigravityScope: .gemini,
    metric: .remaining,
    showProviderTag: true,
    now: expiredNow)
check(miniFiltered.text == nil && miniFiltered.miniBars.map(\.id) == [.antigravity, .codex],
      "miniBars filters by includedProviders in providerOrder")
check(approx(miniFiltered.miniBars[0].remainingFraction ?? -1, 0.66), "miniBars applies antigravityScope .gemini")

// 6. Gauge symbol mapping matches thresholds
check(MenuBarFormatter.gaugeSymbolName(remainingPercent: 0) == "gauge.with.dots.needle.0percent", "gauge 0%")
check(MenuBarFormatter.gaugeSymbolName(remainingPercent: 37) == "gauge.with.dots.needle.33percent", "gauge 37%")
check(MenuBarFormatter.gaugeSymbolName(remainingPercent: 66) == "gauge.with.dots.needle.67percent", "gauge 66%")
check(MenuBarFormatter.gaugeSymbolName(remainingPercent: 100) == "gauge.with.dots.needle.100percent", "gauge 100%")
check(MenuBarDisplayMode.lowest.label(metric: .used, language: .zhHans) == "最高已用", "lowest mode label adapts to used metric")

let mbPinnedUsed = MenuBarFormatter.readout(
    snapshots: [expiredSnap, codexSnap],
    enabledProviders: [.claude, .codex],
    mode: .pinned,
    pinnedProvider: .codex,
    metric: .used,
    showProviderTag: false,
    now: expiredNow)
check(mbPinnedUsed.text == "22%", "menu bar pinned used without tag")

let mbIconOnly = MenuBarFormatter.readout(
    snapshots: [expiredSnap, codexSnap],
    enabledProviders: [.claude, .codex],
    mode: .iconOnly,
    pinnedProvider: .claude,
    metric: .remaining,
    showProviderTag: true,
    now: expiredNow)
check(mbIconOnly.text == nil && mbIconOnly.remainingPercent == 70, "menu bar icon only keeps gauge level")

let mbMiniBars = MenuBarFormatter.readout(
    snapshots: [expiredSnap, codexSnap],
    enabledProviders: [.claude, .codex],
    providerOrder: [.codex, .claude],
    mode: .miniBars,
    pinnedProvider: .claude,
    metric: .remaining,
    showProviderTag: true,
    now: expiredNow)
check(mbMiniBars.text == nil && mbMiniBars.miniBars.count == 2, "mini bars count matches enabled providers")
check(mbMiniBars.miniBars[0].id == .codex && approx(mbMiniBars.miniBars[0].remainingFraction ?? -1, 0.78),
      "mini bars respect providerOrder")

// MARK: - Quota alert evaluator

var notifiedKeys = Set<String>()
let resetCycleA = Date(timeIntervalSince1970: 1_800_010_000)
let resetCycleB = Date(timeIntervalSince1970: 1_800_028_000)
let beforeAlert = ProviderSnapshot(
    id: .claude,
    state: .ok,
    windows: [QuotaWindow(id: "5h", label: "5 小时窗口", usedPercent: 72, resetsAt: resetCycleA)])
let crossedAlert = ProviderSnapshot(
    id: .claude,
    state: .ok,
    windows: [QuotaWindow(id: "5h", label: "5 小时窗口", usedPercent: 88, resetsAt: resetCycleA)])
let alertEvents1 = QuotaAlertEvaluator.evaluate(
    previous: beforeAlert,
    current: crossedAlert,
    thresholdPercent: 85,
    alreadyNotifiedKeys: &notifiedKeys)
check(alertEvents1.count == 1 && alertEvents1[0].kind == .highUsage, "alert fires on threshold crossing")

let alertEventsDup = QuotaAlertEvaluator.evaluate(
    previous: beforeAlert,
    current: crossedAlert,
    thresholdPercent: 85,
    alreadyNotifiedKeys: &notifiedKeys)
check(alertEventsDup.isEmpty, "alert deduplicates within same reset cycle")

let recoveredSnap = ProviderSnapshot(
    id: .claude,
    state: .ok,
    windows: [QuotaWindow(id: "5h", label: "5 小时窗口", usedPercent: 5, resetsAt: resetCycleB)])
let alertEventsReset = QuotaAlertEvaluator.evaluate(
    previous: crossedAlert,
    current: recoveredSnap,
    thresholdPercent: 85,
    alreadyNotifiedKeys: &notifiedKeys)
check(alertEventsReset.count == 1 && alertEventsReset[0].kind == .resetRecovered, "alert fires on reset recovery")

// MARK: - Localization & AppVersion

let utcCal: Calendar = {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!
    return cal
}()
let baseTime = ISO8601.date("2026-12-07T10:00:00Z")!

check(Format.resetCountdown(seconds: 2 * 3600 + 14 * 60, language: .en) == "Resets in 2h 14m", "en countdown")
check(Format.paceStatus(usedFraction: 0.72, elapsedFraction: 0.50, language: .en) == Format.PaceStatus(text: "Fast +22%", isFast: true),
      "en pace fast")
check(Format.windowLabel("5 小时窗口", language: .en) == "5-Hour Window", "en window label")
check(Format.windowLabel("Gemini · 5 小时", language: .en) == "Gemini · 5h", "en antigravity label")
check(Format.resetClockTime(ISO8601.date("2026-12-08T08:05:00Z"), now: baseTime, calendar: utcCal, language: .en) == "Tmr 08:05",
      "en reset clock tomorrow")

check(AppVersion("v0.4.0")! > AppVersion("0.3.10")!, "semver major/minor compare")
check(AppVersion("0.3.10")! > AppVersion("0.3.2")!, "semver numeric patch compare")
check(AppVersion("v0.4.0") == AppVersion("0.4.0"), "semver strips v prefix")
check(AppVersion("not-a-version") == nil, "semver rejects invalid string")

check(Format.paceStatus(usedFraction: 0.72, elapsedFraction: 0.50) == Format.PaceStatus(text: "偏快 +22%", isFast: true),
      "pace fast")
check(Format.paceStatus(usedFraction: 0.30, elapsedFraction: 0.50) == Format.PaceStatus(text: "富余 20%", isFast: false),
      "pace spare")
check(Format.paceStatus(usedFraction: 0.52, elapsedFraction: 0.50) == Format.PaceStatus(text: "持平", isFast: false),
      "pace steady")
check(Format.paceStatus(usedFraction: 0.50, elapsedFraction: 0.02) == nil, "pace hidden early in window")

check(Format.resetClockTime(ISO8601.date("2026-12-07T15:30:00Z"), now: baseTime, calendar: utcCal) == "15:30",
      "reset clock same day")
check(Format.resetClockTime(ISO8601.date("2026-12-08T08:05:00Z"), now: baseTime, calendar: utcCal) == "明天 08:05",
      "reset clock tomorrow")

check(HTTP.parseRetryAfter("120") == 120, "Retry-After numeric seconds")
check(HTTP.parseRetryAfter("Mon, 07 Dec 2026 10:05:00 GMT", now: baseTime) == 300, "Retry-After HTTP-date")

MemoryTokenCache.shared.store(token: "tok-1", expiresIn: 600, forKey: "test-key", now: baseTime)
check(MemoryTokenCache.shared.token(forKey: "test-key", now: baseTime) == "tok-1", "token cache hit")
check(MemoryTokenCache.shared.token(forKey: "test-key", now: baseTime.addingTimeInterval(550)) == nil,
      "token cache respects leeway")
MemoryTokenCache.shared.invalidate(forKey: "test-key")
check(MemoryTokenCache.shared.token(forKey: "test-key", now: baseTime) == nil, "token cache invalidate")

// MARK: - Provider order

check(
    ProviderOrder.normalized([.codex, .claude]) == [.codex, .claude, .gemini, .antigravity],
    "order fills missing providers")
check(
    ProviderOrder.normalized([.gemini, .gemini]) == [.gemini, .claude, .codex, .antigravity],
    "order de-duplicates")
check(
    ProviderOrder.moving([.claude, .codex, .gemini, .antigravity], id: .claude, by: 1)
        == [.codex, .claude, .gemini, .antigravity],
    "order moves down")
check(
    ProviderOrder.moving([.claude, .codex, .gemini, .antigravity], id: .antigravity, by: -2)
        == [.claude, .antigravity, .codex, .gemini],
    "order moves up")
check(
    ProviderOrder.moving([.claude, .codex, .gemini, .antigravity], id: .claude, by: -1)
        == [.claude, .codex, .gemini, .antigravity],
    "order clamps at top")
check(
    ProviderOrder.moving([.claude, .codex, .gemini, .antigravity], source: .antigravity, before: .claude)
        == [.antigravity, .claude, .codex, .gemini],
    "order drags before target")

if failures == 0 {
    print("✓ All smoke tests passed")
    exit(0)
} else {
    print("✗ \(failures) test(s) failed")
    exit(1)
}
