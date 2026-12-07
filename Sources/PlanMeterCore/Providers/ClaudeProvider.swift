import Foundation

public struct ClaudeCredentials: Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var subscriptionType: String?
    public var rateLimitTier: String?
    public var expiresAt: Date?

    public static func load() -> ClaudeCredentials? {
        // A plaintext file is preferred: reading it needs no Keychain prompt.
        // Cache each lookup so a timed-out Keychain read is never attempted twice.
        let fileCreds = self.fromFile()
        if let fileCreds, fileCreds.isFresh { return fileCreds }
        let keychainCreds = self.fromKeychain()
        if let keychainCreds, keychainCreds.isFresh { return keychainCreds }
        return fileCreds ?? keychainCreds
    }

    public var isFresh: Bool {
        guard let expiresAt else { return true }
        return expiresAt.timeIntervalSinceNow > 10
    }

    private static func fromFile() -> ClaudeCredentials? {
        let path = NSHomeDirectory() + "/.claude/.credentials.json"
        guard let root = FileReader.jsonDictionary(path) else { return nil }
        return self.parse(root)
    }

    private static func fromKeychain() -> ClaudeCredentials? {
        // Claude Code stores one item per signed-in account under this service,
        // with the login user as the account name. Try that first, then the
        // default item. Reads go through the `security` CLI with a timeout so a
        // pending Keychain dialog can never wedge a refresh.
        let accounts: [String?] = [NSUserName(), nil]
        for account in accounts {
            guard let data = KeychainReader.data(service: "Claude Code-credentials", account: account),
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let credentials = self.parse(root)
            else { continue }
            return credentials
        }
        return nil
    }

    static func parse(_ root: [String: Any]) -> ClaudeCredentials? {
        guard let oauth = root["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty
        else { return nil }
        return ClaudeCredentials(
            accessToken: token,
            refreshToken: oauth["refreshToken"] as? String,
            subscriptionType: oauth["subscriptionType"] as? String,
            rateLimitTier: oauth["rateLimitTier"] as? String,
            expiresAt: ISO8601.dateFromEpoch(oauth["expiresAt"]))
    }
}

public struct ClaudeProvider: UsageProvider {
    public let id: ProviderID = .claude

    public init() {}

    public func fetch(now: Date) async -> ProviderSnapshot {
        guard let credentials = ClaudeCredentials.load() else {
            return failureSnapshot(
                id: self.id,
                state: .needsLogin,
                message: "未找到 Claude Code 登录凭据。\(loginHint(for: self.id))。",
                now: now)
        }

        let plan = Format.claudePlan(
            subscriptionType: credentials.subscriptionType,
            rateLimitTier: credentials.rateLimitTier)

        guard credentials.isFresh else {
            return failureSnapshot(
                id: self.id,
                state: .needsLogin,
                message: "Claude 登录已过期。\(loginHint(for: self.id))。",
                plan: plan,
                now: now)
        }

        do {
            let json = try await Self.fetchUsage(accessToken: credentials.accessToken)
            let windows = Self.parseWindows(json)
            guard !windows.isEmpty else {
                throw QuotaParseError.missingFields("five_hour / seven_day")
            }
            return ProviderSnapshot(
                id: self.id,
                plan: plan,
                state: .ok,
                windows: windows,
                updatedAt: now)
        } catch let error as HTTPError where error.status == 401 || error.status == 403 {
            return failureSnapshot(
                id: self.id,
                state: .needsLogin,
                message: "Claude 登录凭据被拒绝（HTTP \(error.status)）。\(loginHint(for: self.id))。",
                errorDetail: error.diagnosticSummary,
                plan: plan,
                now: now)
        } catch let error as HTTPError where error.status == 429 {
            let cooldown = max(error.retryAfterSeconds ?? 300, 60)
            return failureSnapshot(
                id: self.id,
                state: .error,
                message: "Anthropic 正在限流（HTTP 429），将延后自动重试。",
                errorDetail: error.diagnosticSummary,
                retryAfter: now.addingTimeInterval(cooldown),
                plan: plan,
                now: now)
        } catch let error as HTTPError {
            return failureSnapshot(
                id: self.id,
                state: .error,
                message: error.localizedDescription,
                errorDetail: error.diagnosticSummary,
                plan: plan,
                now: now)
        } catch {
            return failureSnapshot(
                id: self.id,
                state: .error,
                message: error.localizedDescription,
                plan: plan,
                now: now)
        }
    }

    static func fetchUsage(accessToken: String) async throws -> [String: Any] {
        guard let url = URL(string: "https://api.anthropic.com/api/oauth/usage") else {
            throw QuotaParseError.invalidResponse("bad URL")
        }
        return try await HTTP.json(url, headers: [
            "Authorization": "Bearer \(accessToken)",
            "Accept": "application/json",
            "anthropic-beta": "oauth-2025-04-20",
            "User-Agent": "PlanMeter/1.0 (macOS)",
        ])
    }

    static func parseWindows(_ json: [String: Any]) -> [QuotaWindow] {
        var windows: [QuotaWindow] = []

        func addWindow(key: String, id: String, label: String, minutes: Int) {
            guard let object = json[key] as? [String: Any],
                  let utilization = number(object["utilization"])
            else { return }
            windows.append(QuotaWindow(
                id: id,
                label: label,
                usedPercent: utilization,
                windowMinutes: minutes,
                resetsAt: ISO8601.date(object["resets_at"] as? String)))
        }

        addWindow(key: "five_hour", id: "five_hour", label: "5 小时窗口", minutes: 300)
        addWindow(key: "seven_day", id: "seven_day", label: "每周额度", minutes: 7 * 24 * 60)

        var seenScopedModels = Set<String>()
        // Newer responses expose model-scoped weekly limits in `limits`.
        if let limits = json["limits"] as? [[String: Any]] {
            for (index, limit) in limits.enumerated() {
                guard (limit["kind"] as? String) == "weekly_scoped",
                      let percent = number(limit["percent"])
                else { continue }
                let scope = limit["scope"] as? [String: Any]
                let model = scope?["model"] as? [String: Any]
                let name = (model?["display_name"] as? String) ?? (model?["id"] as? String) ?? "模型"
                seenScopedModels.insert(name.lowercased())
                windows.append(QuotaWindow(
                    id: "scope-\(index)",
                    label: "\(name) 每周",
                    usedPercent: percent,
                    windowMinutes: 7 * 24 * 60,
                    resetsAt: ISO8601.date(limit["resets_at"] as? String)))
            }
        }

        // Legacy/co-existing model-scoped weekly fields: include even when `seven_day` is present,
        // unless already covered by `limits`.
        if !seenScopedModels.contains(where: { $0.contains("sonnet") }) {
            addWindow(key: "seven_day_sonnet", id: "seven_day_sonnet", label: "Sonnet 每周", minutes: 7 * 24 * 60)
        }
        if !seenScopedModels.contains(where: { $0.contains("opus") }) {
            addWindow(key: "seven_day_opus", id: "seven_day_opus", label: "Opus 每周", minutes: 7 * 24 * 60)
        }

        if let extra = json["extra_usage"] as? [String: Any],
           (extra["is_enabled"] as? Bool) != false
        {
            let utilization = number(extra["utilization"])
            let spent = number(extra["spent_usd"])
            let limit = number(extra["limit_usd"])
            if utilization != nil || spent != nil {
                let note: String?
                if let spent, let limit {
                    note = String(format: "$%.2f / $%.2f", spent, limit)
                } else {
                    note = nil
                }
                let resetDate = ISO8601.date(extra["resets_at"] as? String)
                let monthMinutes: Int = {
                    guard let resetDate,
                          let prevMonth = Calendar.current.date(byAdding: .month, value: -1, to: resetDate)
                    else { return 30 * 24 * 60 }
                    let mins = Int((resetDate.timeIntervalSince(prevMonth) / 60).rounded())
                    return mins > 0 ? mins : 30 * 24 * 60
                }()
                windows.append(QuotaWindow(
                    id: "extra_usage",
                    label: "额外用量",
                    usedPercent: utilization ?? ((spent ?? 0) / max(limit ?? 1, 0.01) * 100),
                    windowMinutes: monthMinutes,
                    resetsAt: resetDate,
                    note: note,
                    countsTowardSummary: false))
            }
        }

        return windows
    }
}
