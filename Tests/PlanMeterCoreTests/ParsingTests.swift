import XCTest
@testable import PlanMeterCore

final class ParsingTests: XCTestCase {
    func testClaudeWindowsAndScopedLimit() {
        let json: [String: Any] = [
            "five_hour": ["utilization": 12.5, "resets_at": "2026-12-07T18:00:00Z"],
            "seven_day": ["utilization": 45, "resets_at": "2026-12-11T12:00:00Z"],
            "seven_day_opus": ["utilization": 30, "resets_at": "2026-12-11T12:00:00Z"],
            "limits": [
                [
                    "kind": "weekly_scoped",
                    "percent": 75,
                    "resets_at": "2026-12-11T12:00:00Z",
                    "scope": ["model": ["display_name": "Fable"]],
                ],
            ],
            "extra_usage": [
                "is_enabled": true,
                "utilization": 92,
                "spent_usd": 3.2,
                "limit_usd": 20,
                "resets_at": "2027-01-01T00:00:00Z",
            ],
        ]

        let windows = ClaudeProvider.parseWindows(json)
        XCTAssertEqual(windows.count, 5)
        XCTAssertEqual(windows[0].label, "5 小时窗口")
        XCTAssertEqual(windows[0].usedPercent, 12.5, accuracy: 0.001)
        XCTAssertEqual(windows[0].windowMinutes, 300)
        XCTAssertEqual(windows[1].label, "每周额度")
        XCTAssertEqual(windows[2].label, "Fable 每周")
        XCTAssertEqual(windows[2].usedPercent, 75, accuracy: 0.001)
        XCTAssertEqual(windows[3].label, "Opus 每周")
        XCTAssertEqual(windows[4].note, "$3.20 / $20.00")
        XCTAssertFalse(windows[4].countsTowardSummary)
    }

    func testClaudePlanLabels() {
        XCTAssertEqual(
            Format.claudePlan(subscriptionType: "max", rateLimitTier: "default_claude_max_20x"),
            "Max 20x")
        XCTAssertEqual(Format.claudePlan(subscriptionType: "pro", rateLimitTier: nil), "Pro")
        XCTAssertNil(Format.claudePlan(subscriptionType: "free", rateLimitTier: nil))
    }

    func testCodexWindowsFromUsageAPI() {
        let json: [String: Any] = [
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
        ]

        let parsed = CodexProvider.parseUsage(json)
        XCTAssertEqual(parsed.planType, "plus")
        XCTAssertEqual(parsed.windows.count, 2)
        XCTAssertEqual(parsed.windows[0].label, "5 小时窗口")
        XCTAssertEqual(parsed.windows[0].windowMinutes, 300)
        XCTAssertEqual(parsed.windows[0].resetsAt, Date(timeIntervalSince1970: 1_797_000_000))
        XCTAssertEqual(parsed.windows[1].label, "每周额度")
        XCTAssertEqual(parsed.windows[1].windowMinutes, 10_080)
        XCTAssertEqual(parsed.windows[1].note, "可用重置券 ×2")
        XCTAssertEqual(Format.codexPlan("plus"), "Plus")
    }

    func testGeminiQuotaFamiliesKeepLowestPerModel() {
        let json: [String: Any] = [
            "buckets": [
                [
                    "modelId": "gemini-3-pro-preview",
                    "tokenType": "REQUESTS",
                    "remainingFraction": 0.72,
                    "resetTime": "2026-12-08T00:00:00Z",
                ],
                [
                    "modelId": "gemini-3-pro-preview",
                    "tokenType": "INPUT_TOKENS",
                    "remainingFraction": 0.40,
                    "resetTime": "2026-12-08T00:00:00Z",
                ],
                [
                    "modelId": "gemini-2.5-flash",
                    "remainingFraction": 0.9,
                    "resetTime": "2026-12-08T00:00:00Z",
                ],
                [
                    "modelId": "gemini-2.5-flash-lite",
                    "remainingFraction": 0.95,
                    "resetTime": "2026-12-08T00:00:00Z",
                ],
            ],
        ]

        let windows = GeminiProvider.parseQuota(json)
        XCTAssertEqual(windows.map(\.label), ["Pro（每日）", "Flash（每日）", "Flash Lite（每日）"])
        XCTAssertEqual(windows[0].usedPercent, 60, accuracy: 0.001)
        XCTAssertEqual(windows[0].windowMinutes, 1440)
        XCTAssertEqual(windows[0].note, "gemini-3-pro-preview")
        XCTAssertEqual(windows[1].usedPercent, 10, accuracy: 0.001)
    }

    func testAntigravityQuotaSummary() {
        let json: [String: Any] = [
            "response": [
                "groups": [
                    [
                        "displayName": "Gemini Models",
                        "buckets": [
                            [
                                "bucketId": "gemini-weekly",
                                "displayName": "Weekly",
                                "remainingFraction": 0.25,
                                "resetTime": "2026-12-12T00:00:00Z",
                                "window": "weekly",
                            ],
                            [
                                "bucketId": "gemini-5h",
                                "displayName": "5-hour",
                                "remainingFraction": 0.8,
                                "resetTime": "2026-12-07T20:00:00Z",
                                "window": "5h",
                            ],
                        ],
                    ],
                    [
                        "displayName": "Claude and GPT Models",
                        "buckets": [
                            [
                                "bucketId": "claude-weekly",
                                "displayName": "Weekly",
                                "remaining": ["remainingFraction": 0.5],
                                "resetTime": "2026-12-12T00:00:00Z",
                                "window": "weekly",
                            ],
                        ],
                    ],
                ],
            ],
        ]

        let windows = AntigravityProvider.parseQuotaSummary(json)
        XCTAssertEqual(windows.count, 3)
        // Session bucket sorts before weekly buckets.
        XCTAssertEqual(windows[0].label, "Gemini · 5 小时")
        XCTAssertEqual(windows[0].usedPercent, 20, accuracy: 0.001)
        XCTAssertEqual(windows[0].windowMinutes, 300)
        XCTAssertEqual(windows[1].label, "Gemini · 每周")
        XCTAssertEqual(windows[1].usedPercent, 75, accuracy: 0.001)
        XCTAssertEqual(windows[2].label, "Claude/GPT · 每周")
        XCTAssertEqual(windows[2].usedPercent, 50, accuracy: 0.001)
    }

    func testAntigravityPlanNormalization() {
        XCTAssertEqual(Format.antigravityPlan("Antigravity Pro"), "Pro")
        XCTAssertEqual(Format.antigravityPlan("Free"), "Free")
        XCTAssertNil(Format.antigravityPlan("   "))
    }
}

final class ProviderOrderTests: XCTestCase {
    func testNormalizationAndMoves() {
        XCTAssertEqual(
            ProviderOrder.normalized([.codex, .claude]),
            [.codex, .claude, .gemini, .antigravity])
        XCTAssertEqual(
            ProviderOrder.normalized([.gemini, .gemini]),
            [.gemini, .claude, .codex, .antigravity])
        XCTAssertEqual(
            ProviderOrder.moving([.claude, .codex, .gemini, .antigravity], id: .claude, by: 1),
            [.codex, .claude, .gemini, .antigravity])
        XCTAssertEqual(
            ProviderOrder.moving([.claude, .codex, .gemini, .antigravity], id: .antigravity, by: -2),
            [.claude, .antigravity, .codex, .gemini])
        XCTAssertEqual(
            ProviderOrder.moving([.claude, .codex, .gemini, .antigravity], id: .claude, by: -1),
            [.claude, .codex, .gemini, .antigravity])
        XCTAssertEqual(
            ProviderOrder.moving([.claude, .codex, .gemini, .antigravity], source: .antigravity, before: .claude),
            [.antigravity, .claude, .codex, .gemini])
    }
}

final class PaceTests: XCTestCase {
    func testWindowStartAndElapsedFraction() {
        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        let window = QuotaWindow(
            id: "w",
            label: "5 小时",
            usedPercent: 50,
            windowMinutes: 300,
            resetsAt: reset)

        let start = window.startsAt()
        XCTAssertEqual(start, reset.addingTimeInterval(-18_000))

        let halfway = start!.addingTimeInterval(9_000)
        XCTAssertEqual(window.elapsedFraction(now: halfway)!, 0.5, accuracy: 0.0001)

        let before = start!.addingTimeInterval(-100)
        XCTAssertEqual(window.elapsedFraction(now: before), 0)

        let after = reset.addingTimeInterval(100)
        XCTAssertEqual(window.elapsedFraction(now: after), 1)
    }

    func testCountdownFormatting() {
        XCTAssertEqual(Format.resetCountdown(seconds: 0), "即将重置")
        XCTAssertEqual(Format.resetCountdown(seconds: 30), "不到 1 分钟后重置")
        XCTAssertEqual(Format.resetCountdown(seconds: 2 * 3600 + 14 * 60), "2 小时 14 分后重置")
        XCTAssertEqual(Format.resetCountdown(seconds: 3 * 86400 + 2 * 3600), "3 天 2 小时后重置")
        XCTAssertEqual(Format.compactCountdown(seconds: 2 * 3600 + 14 * 60), "2h 14m")
    }

    func testLowestRemainingPercent() {
        let snapshot = ProviderSnapshot(
            id: .claude,
            state: .ok,
            windows: [
                QuotaWindow(id: "a", label: "a", usedPercent: 20),
                QuotaWindow(id: "b", label: "b", usedPercent: 74.6),
            ])
        XCTAssertEqual(snapshot.lowestRemainingPercent, 25)
    }
}
