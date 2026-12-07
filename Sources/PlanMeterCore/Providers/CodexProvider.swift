import Foundation

public struct CodexCredentials: Sendable {
    public var accessToken: String
    public var idToken: String?
    public var accountID: String?
    public var planType: String?

    public static func load() -> CodexCredentials? {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? (NSHomeDirectory() + "/.codex")
        guard let root = FileReader.jsonDictionary(home + "/auth.json"),
              let tokens = root["tokens"] as? [String: Any]
        else { return nil }
        let access = (tokens["access_token"] as? String) ?? (tokens["id_token"] as? String)
        guard let access, !access.isEmpty else { return nil }
        let idToken = tokens["id_token"] as? String

        let plan = JWT.nestedString(access, path: ["https://api.openai.com/auth", "chatgpt_plan_type"])
            ?? idToken.flatMap { JWT.nestedString($0, path: ["https://api.openai.com/auth", "chatgpt_plan_type"]) }
            ?? JWT.string(access, key: "chatgpt_plan_type")

        return CodexCredentials(
            accessToken: access,
            idToken: idToken,
            accountID: tokens["account_id"] as? String,
            planType: plan)
    }

    public var email: String? {
        if let idToken, let email = JWT.string(idToken, key: "email") { return email }
        return JWT.string(self.accessToken, key: "email")
    }
}

public struct CodexProvider: UsageProvider {
    public let id: ProviderID = .codex

    public init() {}

    public func fetch(now: Date) async -> ProviderSnapshot {
        guard let credentials = CodexCredentials.load() else {
            return failureSnapshot(
                id: self.id,
                state: .needsLogin,
                message: "未找到 Codex 登录凭据。\(loginHint(for: self.id))。",
                now: now)
        }

        let jwtPlan = Format.codexPlan(credentials.planType)
        var httpFailure: Error?

        do {
            let json = try await Self.fetchUsage(credentials: credentials)
            let parsed = Self.parseUsage(json)
            if !parsed.windows.isEmpty {
                let plan = Format.codexPlan(parsed.planType) ?? jwtPlan
                return ProviderSnapshot(
                    id: self.id,
                    plan: plan,
                    account: credentials.email,
                    state: .ok,
                    windows: parsed.windows,
                    updatedAt: now)
            }
        } catch {
            // Expired tokens and API drift both land here; the local official
            // app-server can refresh the token and is the authoritative fallback.
            httpFailure = error
        }

        if let appServer = await Self.fetchViaAppServer() {
            return ProviderSnapshot(
                id: self.id,
                plan: Format.codexPlan(appServer.planType) ?? jwtPlan,
                account: credentials.email,
                state: appServer.windows.isEmpty ? .error : .ok,
                windows: appServer.windows,
                message: appServer.windows.isEmpty ? "Codex 后端未返回额度窗口。" : nil,
                updatedAt: now)
        }

        if let httpError = httpFailure as? HTTPError {
            if httpError.status == 401 || httpError.status == 403 {
                return failureSnapshot(
                    id: self.id,
                    state: .needsLogin,
                    message: "Codex 登录已失效（HTTP \(httpError.status)）。\(loginHint(for: self.id))。",
                    errorDetail: httpError.diagnosticSummary,
                    plan: jwtPlan,
                    account: credentials.email,
                    now: now)
            }
            if httpError.status == 429 {
                let cooldown = max(httpError.retryAfterSeconds ?? 300, 60)
                return failureSnapshot(
                    id: self.id,
                    state: .error,
                    message: "Codex 接口正在限流（HTTP 429），将延后自动重试。",
                    errorDetail: httpError.diagnosticSummary,
                    retryAfter: now.addingTimeInterval(cooldown),
                    plan: jwtPlan,
                    account: credentials.email,
                    now: now)
            }
            return failureSnapshot(
                id: self.id,
                state: .error,
                message: "无法读取 Codex 额度（\(httpError.localizedDescription)）。",
                errorDetail: httpError.diagnosticSummary,
                plan: jwtPlan,
                account: credentials.email,
                now: now)
        }

        let reason = httpFailure.map { "（\($0.localizedDescription)）" } ?? ""
        return failureSnapshot(
            id: self.id,
            state: .error,
            message: "无法读取 Codex 额度\(reason)。打开 Codex 刷新登录后再试。",
            plan: jwtPlan,
            account: credentials.email,
            now: now)
    }

    // MARK: - OAuth usage API

    struct ParsedUsage {
        var planType: String?
        var windows: [QuotaWindow]
    }

    static func fetchUsage(credentials: CodexCredentials) async throws -> [String: Any] {
        var headers = [
            "Authorization": "Bearer \(credentials.accessToken)",
            "Accept": "application/json",
            "User-Agent": "PlanMeter/1.0 (macOS)",
        ]
        if let accountID = credentials.accountID, !accountID.isEmpty {
            headers["ChatGPT-Account-Id"] = accountID
        }

        let endpoints = [
            "https://chatgpt.com/backend-api/wham/usage",
            "https://chatgpt.com/backend-api/codex/usage",
        ]
        var lastError: Error?
        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            do {
                let json = try await HTTP.json(url, headers: headers)
                if json["rate_limit"] != nil || json["rate_limits"] != nil {
                    return json
                }
            } catch {
                lastError = error
            }
        }
        throw lastError ?? QuotaParseError.missingFields("rate_limit")
    }

    static func parseUsage(_ json: [String: Any]) -> ParsedUsage {
        var windows: [QuotaWindow] = []

        func parseWindow(_ object: Any?, id: String, fallbackLabel: String) -> QuotaWindow? {
            guard let object = object as? [String: Any],
                  let used = number(object["used_percent"])
            else { return nil }
            let seconds = number(object["limit_window_seconds"]).map(Int.init)
            let minutes = seconds.map { $0 / 60 }
            let label: String
            if let minutes {
                label = self.windowLabel(minutes: minutes, fallback: fallbackLabel)
            } else {
                label = fallbackLabel
            }
            return QuotaWindow(
                id: id,
                label: label,
                usedPercent: used,
                windowMinutes: minutes,
                resetsAt: ISO8601.dateFromEpoch(object["reset_at"] ?? object["resets_at"]))
        }

        let rateLimit = (json["rate_limit"] as? [String: Any]) ?? (json["rate_limits"] as? [String: Any])
        if let rateLimit {
            if let primary = parseWindow(rateLimit["primary_window"], id: "primary", fallbackLabel: "5 小时窗口") {
                windows.append(primary)
            }
            if let secondary = parseWindow(rateLimit["secondary_window"], id: "secondary", fallbackLabel: "每周额度") {
                windows.append(secondary)
            }
        }

        if let additional = json["additional_rate_limits"] as? [[String: Any]] {
            for (index, entry) in additional.enumerated() {
                let name = (entry["limit_name"] as? String) ?? (entry["metered_feature"] as? String) ?? "模型额度"
                let inner = entry["rate_limit"] as? [String: Any] ?? entry
                if let primary = parseWindow(inner["primary_window"], id: "additional-\(index)-primary", fallbackLabel: name) {
                    windows.append(QuotaWindow(
                        id: primary.id,
                        label: "\(name) · \(primary.label)",
                        usedPercent: primary.usedPercent,
                        windowMinutes: primary.windowMinutes,
                        resetsAt: primary.resetsAt))
                }
                if let secondary = parseWindow(inner["secondary_window"], id: "additional-\(index)-secondary", fallbackLabel: name) {
                    windows.append(QuotaWindow(
                        id: secondary.id,
                        label: "\(name) · \(secondary.label)",
                        usedPercent: secondary.usedPercent,
                        windowMinutes: secondary.windowMinutes,
                        resetsAt: secondary.resetsAt))
                }
            }
        }

        // Banked reset credits apply to the core plan window rather than an
        // arbitrary additional model-scoped window.
        if let credits = json["rate_limit_reset_credits"] as? [String: Any],
           let count = number(credits["available_count"]), count > 0,
           !windows.isEmpty
        {
            let targetIndex = windows.firstIndex(where: { $0.id == "secondary" })
                ?? windows.firstIndex(where: { $0.id == "primary" })
                ?? (windows.count - 1)
            let note = "可用重置券 ×\(Int(count))"
            if let existing = windows[targetIndex].note, !existing.isEmpty {
                windows[targetIndex].note = "\(existing) · \(note)"
            } else {
                windows[targetIndex].note = note
            }
        }

        return ParsedUsage(planType: json["plan_type"] as? String, windows: windows)
    }

    static func windowLabel(minutes: Int, fallback: String) -> String {
        switch minutes {
        case 300: return "5 小时窗口"
        case 1440: return "每日额度"
        case 10_080: return "每周额度"
        default: break
        }
        if minutes >= 24 * 60, minutes % (24 * 60) == 0 {
            return "\(minutes / (24 * 60)) 天窗口"
        }
        if minutes >= 60, minutes % 60 == 0 {
            return "\(minutes / 60) 小时窗口"
        }
        return fallback
    }

    // MARK: - Official app-server fallback

    struct AppServerUsage {
        var planType: String?
        var windows: [QuotaWindow]
    }

    static func fetchViaAppServer() async -> AppServerUsage? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: self.runAppServer())
            }
        }
    }

    static func runAppServer() -> AppServerUsage? {
        guard let executable = self.codexExecutableURL() else { return nil }

        let process = Process()
        process.executableURL = executable
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser

        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var finished = false
        var buffer = Data()
        var response: Data?

        func finishOnce() {
            lock.lock()
            let shouldSignal = !finished
            finished = true
            lock.unlock()
            if shouldSignal { semaphore.signal() }
        }

        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                finishOnce()
                return
            }
            lock.lock()
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<newline])
                buffer.removeSubrange(...newline)
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      (object["id"] as? NSNumber)?.intValue == 1
                else { continue }
                if object["result"] is [String: Any] {
                    response = line
                }
                lock.unlock()
                finishOnce()
                return
            }
            lock.unlock()
        }
        process.terminationHandler = { _ in finishOnce() }

        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            return nil
        }

        let messages: [[String: Any]] = [
            ["method": "initialize", "id": 0, "params": ["clientInfo": ["name": "PlanMeter", "title": "PlanMeter", "version": "1.0"]]],
            ["method": "initialized", "params": [:]],
            ["method": "account/rateLimits/read", "id": 1],
        ]
        var requestData = Data()
        for message in messages {
            guard let line = try? JSONSerialization.data(withJSONObject: message) else {
                process.terminate()
                return nil
            }
            requestData.append(line)
            requestData.append(0x0A)
        }
        input.fileHandleForWriting.write(requestData)

        _ = semaphore.wait(timeout: .now() + 15)
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
            let exitDeadline = DispatchTime.now() + .seconds(2)
            let exitWait = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .utility).async {
                process.waitUntilExit()
                exitWait.signal()
            }
            _ = exitWait.wait(timeout: exitDeadline)
        }

        lock.lock()
        let captured = response
        lock.unlock()
        guard let captured,
              let root = (try? JSONSerialization.jsonObject(with: captured)) as? [String: Any]
        else { return nil }
        return self.parseAppServerResponse(root)
    }

    static func parseAppServerResponse(_ root: [String: Any]) -> AppServerUsage? {
        guard let result = root["result"] as? [String: Any] else { return nil }
        var limits = result["rateLimits"] as? [String: Any]
        if limits == nil, let byID = result["rateLimitsByLimitId"] as? [String: Any] {
            limits = byID["codex"] as? [String: Any]
        }
        guard let limits else { return nil }

        struct Window {
            var percent: Double
            var minutes: Int
            var resetsAt: Date?
        }

        var parsed: [Window] = []
        for key in ["primary", "secondary"] {
            guard let object = limits[key] as? [String: Any],
                  let used = number(object["usedPercent"]),
                  let minutes = number(object["windowDurationMins"])
            else { continue }
            parsed.append(Window(
                percent: used,
                minutes: Int(minutes),
                resetsAt: ISO8601.dateFromEpoch(object["resetsAt"])))
        }
        parsed.sort { $0.minutes < $1.minutes }

        let windows = parsed.map { window -> QuotaWindow in
            QuotaWindow(
                id: "appserver-\(window.minutes)",
                label: self.windowLabel(minutes: window.minutes, fallback: "额度窗口"),
                usedPercent: window.percent,
                windowMinutes: window.minutes,
                resetsAt: window.resetsAt)
        }

        return AppServerUsage(planType: limits["planType"] as? String, windows: windows)
    }

    static func codexExecutableURL() -> URL? {
        let home = NSHomeDirectory()
        var candidates = [
            "/Applications/ChatGPT.app/Contents/Resources/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            home + "/.local/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
        ]
        for path in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            candidates.append(String(path) + "/codex")
        }
        return candidates
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map(URL.init(fileURLWithPath:))
    }
}
