import Foundation

public struct GeminiCredentials: Sendable {
    public var accessToken: String?
    public var refreshToken: String?
    public var idToken: String?
    public var expiresAt: Date?

    public struct OAuthClient: Sendable {
        public let id: String
        public let secret: String
    }

    public static func load() -> GeminiCredentials? {
        let home = NSHomeDirectory()
        guard let root = FileReader.jsonDictionary(home + "/.gemini/oauth_creds.json") else {
            return nil
        }
        return GeminiCredentials(
            accessToken: root["access_token"] as? String,
            refreshToken: root["refresh_token"] as? String,
            idToken: root["id_token"] as? String,
            expiresAt: ISO8601.dateFromEpoch(root["expiry_date"]))
    }

    public static func authTypeIsSupported() -> Bool {
        let path = NSHomeDirectory() + "/.gemini/settings.json"
        guard let root = FileReader.jsonDictionary(path),
              let security = root["security"] as? [String: Any],
              let auth = security["auth"] as? [String: Any],
              let selected = auth["selectedType"] as? String
        else { return true }
        return selected != "api-key" && selected != "gemini-api-key" && selected != "vertex-ai"
    }

    public var email: String? {
        self.idToken.flatMap { JWT.string($0, key: "email") }
    }

    public var hostedDomain: String? {
        self.idToken.flatMap { JWT.string($0, key: "hd") }
    }
}

public struct GeminiProvider: UsageProvider {
    public let id: ProviderID = .gemini

    private let sourceProvider: @Sendable () -> GeminiSource
    private let webCookieProvider: @Sendable () async -> String?
    private let webSessionRefresher: (@Sendable () async -> String?)?

    public init(
        sourceProvider: @escaping @Sendable () -> GeminiSource = { .auto },
        webCookieProvider: @escaping @Sendable () async -> String? = { GeminiWebCredentials.loadFallbackCookie() },
        webSessionRefresher: (@Sendable () async -> String?)? = nil)
    {
        self.sourceProvider = sourceProvider
        self.webCookieProvider = webCookieProvider
        self.webSessionRefresher = webSessionRefresher
    }

    public func fetch(now: Date) async -> ProviderSnapshot {
        let source = self.sourceProvider()
        switch source {
        case .app:
            return await self.fetchGeminiApp(now: now)
        case .cli:
            return await self.fetchGeminiCLI(now: now)
        case .auto:
            if let cookie = await self.webCookieProvider(), !cookie.isEmpty {
                return await self.fetchGeminiApp(cookie: cookie, now: now)
            }
            if GeminiCredentials.authTypeIsSupported(), GeminiCredentials.load() != nil {
                return await self.fetchGeminiCLI(now: now)
            }
            return failureSnapshot(
                id: self.id,
                state: .needsLogin,
                message: "尚未连接 Gemini App。点击下方「登录 Gemini App」登录 Google 账号即可查看 5 小时与每周额度。",
                now: now)
        }
    }

    // MARK: - Gemini App (gemini.google.com/usage)

    private func fetchGeminiApp(now: Date) async -> ProviderSnapshot {
        guard let cookie = await self.webCookieProvider(), !cookie.isEmpty else {
            return failureSnapshot(
                id: self.id,
                state: .needsLogin,
                message: "尚未登录 Gemini App。点击下方「登录 Gemini App」或粘贴 Cookie 即可读取额度。",
                now: now)
        }
        return await self.fetchGeminiApp(cookie: cookie, now: now)
    }

    private func fetchGeminiApp(cookie: String, now: Date) async -> ProviderSnapshot {
        let first = await GeminiAppClient.fetch(cookie: cookie, now: now)
        if first.state == .needsLogin,
           let refresher = self.webSessionRefresher,
           let refreshedCookie = await refresher(),
           !refreshedCookie.isEmpty
        {
            return await GeminiAppClient.fetch(cookie: refreshedCookie, now: now)
        }
        return first
    }

    // MARK: - Gemini CLI (cloudcode-pa OAuth)

    private func fetchGeminiCLI(now: Date) async -> ProviderSnapshot {
        guard GeminiCredentials.authTypeIsSupported() else {
            return failureSnapshot(
                id: self.id,
                state: .unsupported,
                message: "Gemini CLI 当前使用 API Key / Vertex AI，无法读取订阅套餐额度。切换到 Gemini App 或 Google 账号登录即可。",
                now: now)
        }
        guard var credentials = GeminiCredentials.load() else {
            return failureSnapshot(
                id: self.id,
                state: .needsLogin,
                message: "未找到 Gemini CLI 登录凭据。运行 gemini 并选择 Google 账号登录。",
                now: now)
        }

        let cacheKey = credentials.refreshToken.map { "gemini:\($0)" }
        if let cacheKey, let cached = MemoryTokenCache.shared.token(forKey: cacheKey, now: now) {
            credentials.accessToken = cached
        } else if credentials.accessToken == nil || (credentials.expiresAt.map { $0 <= now.addingTimeInterval(60) } ?? false) {
            guard let refreshed = try? await Self.refresh(credentials, now: now) else {
                return failureSnapshot(
                    id: self.id,
                    state: .needsLogin,
                    message: "Gemini 登录已过期且无法自动刷新。\(loginHint(for: self.id))。",
                    now: now)
            }
            credentials.accessToken = refreshed
        }
        guard let accessToken = credentials.accessToken else {
            return failureSnapshot(id: self.id, state: .needsLogin, message: loginHint(for: self.id), now: now)
        }

        do {
            return try await Self.fetchWithToken(accessToken, credentials: credentials, now: now)
        } catch let error as HTTPError where error.status == 401 {
            // Tokens can rotate between CLI use and this request (on either
            // loadCodeAssist or retrieveUserQuota); invalidate cache and retry once.
            if let cacheKey { MemoryTokenCache.shared.invalidate(forKey: cacheKey) }
            if credentials.refreshToken?.isEmpty == false {
                do {
                    let refreshed = try await Self.refresh(credentials, now: now)
                    return try await Self.fetchWithToken(refreshed, credentials: credentials, now: now)
                } catch let retryError as HTTPError where retryError.status == 401 || retryError.status == 403 {
                    return failureSnapshot(
                        id: self.id,
                        state: .needsLogin,
                        message: "Gemini 凭据被拒绝（HTTP \(retryError.status)）。\(loginHint(for: self.id))。",
                        errorDetail: retryError.diagnosticSummary,
                        now: now)
                } catch let retryError as HTTPError where retryError.status == 429 {
                    let cooldown = max(retryError.retryAfterSeconds ?? 300, 60)
                    return failureSnapshot(
                        id: self.id,
                        state: .error,
                        message: "Gemini 接口正在限流（HTTP 429），将延后自动重试。",
                        errorDetail: retryError.diagnosticSummary,
                        retryAfter: now.addingTimeInterval(cooldown),
                        now: now)
                } catch let retryError as HTTPError {
                    return failureSnapshot(
                        id: self.id,
                        state: .error,
                        message: retryError.localizedDescription,
                        errorDetail: retryError.diagnosticSummary,
                        now: now)
                } catch {
                    return failureSnapshot(
                        id: self.id,
                        state: .needsLogin,
                        message: "Gemini 登录已过期且无法自动刷新。\(loginHint(for: self.id))。",
                        errorDetail: error.localizedDescription,
                        now: now)
                }
            }
            return failureSnapshot(
                id: self.id,
                state: .needsLogin,
                message: "Gemini 凭据被拒绝（HTTP 401）。\(loginHint(for: self.id))。",
                errorDetail: error.diagnosticSummary,
                now: now)
        } catch let error as HTTPError where error.status == 403 {
            return failureSnapshot(
                id: self.id,
                state: .needsLogin,
                message: "Gemini 凭据被拒绝（HTTP 403）。\(loginHint(for: self.id))。",
                errorDetail: error.diagnosticSummary,
                now: now)
        } catch let error as HTTPError where error.status == 429 {
            let cooldown = max(error.retryAfterSeconds ?? 300, 60)
            return failureSnapshot(
                id: self.id,
                state: .error,
                message: "Gemini 接口正在限流（HTTP 429），将延后自动重试。",
                errorDetail: error.diagnosticSummary,
                retryAfter: now.addingTimeInterval(cooldown),
                now: now)
        } catch let error as HTTPError {
            return failureSnapshot(
                id: self.id,
                state: .error,
                message: error.localizedDescription,
                errorDetail: error.diagnosticSummary,
                now: now)
        } catch {
            return failureSnapshot(
                id: self.id,
                state: .error,
                message: error.localizedDescription,
                now: now)
        }
    }

    private static func fetchWithToken(
        _ accessToken: String,
        credentials: GeminiCredentials,
        now: Date) async throws -> ProviderSnapshot
    {
        let status = try await Self.loadCodeAssist(accessToken: accessToken)
        let plan = Format.geminiPlan(
            tierID: status.tierID,
            paidTierName: status.paidTierName,
            hostedDomain: credentials.hostedDomain)
        let quota = try await Self.fetchQuota(accessToken: accessToken, project: status.project)
        let windows = Self.parseQuota(quota)
        if windows.isEmpty {
            throw QuotaParseError.missingFields("buckets")
        }
        return ProviderSnapshot(
            id: .gemini,
            plan: plan,
            account: credentials.email,
            state: .ok,
            windows: windows,
            updatedAt: now)
    }

    static func refresh(_ credentials: GeminiCredentials, now: Date = Date()) async throws -> String {
        guard let refreshToken = credentials.refreshToken, !refreshToken.isEmpty else {
            throw CredentialError.stale("没有 refresh token")
        }
        guard let client = Self.resolveOAuthClient() else {
            throw CredentialError.stale("未找到本机 Gemini CLI OAuth 客户端配置")
        }
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else {
            throw QuotaParseError.invalidResponse("bad URL")
        }
        let body = HTTP.formBody([
            "client_id": client.id,
            "client_secret": client.secret,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token",
        ])
        let (data, _) = try await HTTP.send(url, method: "POST", headers: [
            "Content-Type": "application/x-www-form-urlencoded",
            "Accept": "application/json",
        ], body: body)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["access_token"] as? String
        else {
            throw QuotaParseError.missingFields("access_token")
        }
        let expiresIn = number(json["expires_in"]) ?? 3600
        MemoryTokenCache.shared.store(token: token, expiresIn: expiresIn, forKey: "gemini:\(refreshToken)", now: now)
        return token
    }

    /// Resolves Gemini CLI's installed-app OAuth client from environment,
    /// local config file, or the installed `gemini-cli` package on disk —
    /// avoiding hardcoded OAuth secrets in source control.
    static func resolveOAuthClient() -> GeminiCredentials.OAuthClient? {
        let env = ProcessInfo.processInfo.environment
        if let id = env["GEMINI_OAUTH_CLIENT_ID"],
           let secret = env["GEMINI_OAUTH_CLIENT_SECRET"],
           !id.isEmpty, !secret.isEmpty
        {
            return GeminiCredentials.OAuthClient(id: id, secret: secret)
        }

        let configPath = NSHomeDirectory() + "/Library/Application Support/PlanMeter/gemini-oauth-client.json"
        if let root = FileReader.jsonDictionary(configPath),
           let id = root["client_id"] as? String,
           let secret = root["client_secret"] as? String,
           !id.isEmpty, !secret.isEmpty
        {
            return GeminiCredentials.OAuthClient(id: id, secret: secret)
        }

        for file in self.geminiCLIOAuthPaths() {
            guard let text = FileReader.text(file),
                  let client = self.extractOAuthClient(from: text)
            else { continue }
            return client
        }
        return nil
    }

    private static func geminiCLIOAuthPaths() -> [String] {
        let home = NSHomeDirectory()
        let relative = "dist/src/code_assist/oauth2.js"
        var candidates: [String] = []

        // Resolve via `gemini` symlink in common bin directories / PATH.
        var binDirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            home + "/.local/bin",
            home + "/.npm-global/bin",
            home + "/.volta/bin",
            home + "/.bun/bin",
        ]
        for entry in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            binDirs.append(String(entry))
        }
        let fm = FileManager.default
        for dir in binDirs {
            let bin = dir + "/gemini"
            guard fm.fileExists(atPath: bin) else { continue }
            let resolved = URL(fileURLWithPath: bin).resolvingSymlinksInPath()
            let packageRoot = resolved.deletingLastPathComponent().deletingLastPathComponent()
            candidates.append(
                packageRoot
                    .appendingPathComponent("node_modules/@google/gemini-cli-core/\(relative)").path)
            candidates.append(
                packageRoot.deletingLastPathComponent()
                    .appendingPathComponent("gemini-cli-core/\(relative)").path)
        }

        // Common global node_modules locations.
        for base in [
            "/opt/homebrew/lib/node_modules/@google",
            "/usr/local/lib/node_modules/@google",
            home + "/.npm-global/lib/node_modules/@google",
        ] {
            candidates.append("\(base)/gemini-cli/node_modules/@google/gemini-cli-core/\(relative)")
            candidates.append("\(base)/gemini-cli-core/\(relative)")
        }

        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted && fm.fileExists(atPath: $0) }
    }

    static func extractOAuthClient(from text: String) -> GeminiCredentials.OAuthClient? {
        guard let idRegex = try? NSRegularExpression(pattern: #"[0-9]+-[A-Za-z0-9_-]+\.apps\.googleusercontent\.com"#),
              let secretRegex = try? NSRegularExpression(pattern: #"GOCSPX-[A-Za-z0-9_-]{20,}"#)
        else { return nil }
        let range = NSRange(location: 0, length: (text as NSString).length)
        guard let idMatch = idRegex.firstMatch(in: text, range: range),
              let secretMatch = secretRegex.firstMatch(in: text, range: range)
        else { return nil }
        let id = (text as NSString).substring(with: idMatch.range)
        let secret = (text as NSString).substring(with: secretMatch.range)
        return GeminiCredentials.OAuthClient(id: id, secret: secret)
    }

    struct CodeAssistStatus {
        var project: String?
        var tierID: String?
        var paidTierName: String?
    }

    static func loadCodeAssist(accessToken: String) async throws -> CodeAssistStatus {
        guard let url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist") else {
            throw QuotaParseError.invalidResponse("bad URL")
        }
        let json = try await HTTP.json(url, method: "POST", headers: [
            "Authorization": "Bearer \(accessToken)",
            "Accept": "application/json",
        ], jsonBody: ["metadata": ["ideType": "GEMINI_CLI", "pluginType": "GEMINI"]])

        let project: String? = {
            if let value = json["cloudaicompanionProject"] as? String { return value }
            if let value = json["cloudaicompanionProject"] as? [String: Any] {
                return (value["id"] as? String) ?? (value["projectId"] as? String)
            }
            return nil
        }()
        let tier = json["currentTier"] as? [String: Any]
        let paid = json["paidTier"] as? [String: Any]
        return CodeAssistStatus(
            project: project,
            tierID: tier?["id"] as? String,
            paidTierName: paid?["name"] as? String)
    }

    static func fetchQuota(accessToken: String, project: String?) async throws -> [String: Any] {
        guard let url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota") else {
            throw QuotaParseError.invalidResponse("bad URL")
        }
        return try await HTTP.json(url, method: "POST", headers: [
            "Authorization": "Bearer \(accessToken)",
            "Accept": "application/json",
        ], jsonBody: project.map { ["project": $0] } ?? [:])
    }

    /// Gemini reports per-model buckets (often several token types per model).
    /// Keep the lowest remaining fraction per model, then collapse each model
    /// family to one visible row (Pro / Flash / Flash Lite).
    static func parseQuota(_ json: [String: Any]) -> [QuotaWindow] {
        guard let buckets = json["buckets"] as? [[String: Any]] else { return [] }

        struct ModelQuota {
            var modelID: String
            var remaining: Double
            var reset: Date?
        }

        var byModel: [String: ModelQuota] = [:]
        for bucket in buckets {
            guard let modelID = bucket["modelId"] as? String,
                  let fraction = number(bucket["remainingFraction"])
            else { continue }
            let reset = ISO8601.date(bucket["resetTime"] as? String)
            if var existing = byModel[modelID] {
                if fraction < existing.remaining {
                    existing.remaining = fraction
                    existing.reset = reset
                    byModel[modelID] = existing
                }
            } else {
                byModel[modelID] = ModelQuota(modelID: modelID, remaining: fraction, reset: reset)
            }
        }
        guard !byModel.isEmpty else { return [] }

        struct Family {
            var name: String
            var members: [ModelQuota]
        }
        var families: [String: Family] = [:]
        var unknown: [ModelQuota] = []

        for quota in byModel.values {
            let lower = quota.modelID.lowercased()
            let family: String?
            if lower.contains("flash-lite") { family = "Flash Lite" }
            else if lower.contains("flash") { family = "Flash" }
            else if lower.contains("pro") { family = "Pro" }
            else { family = nil }

            if let family {
                families[family, default: Family(name: family, members: [])].members.append(quota)
            } else {
                unknown.append(quota)
            }
        }

        var windows: [QuotaWindow] = []
        for name in ["Pro", "Flash", "Flash Lite"] {
            guard let family = families[name],
                  let worst = family.members.min(by: { $0.remaining < $1.remaining })
            else { continue }
            let modelNote = family.members
                .map(\.modelID)
                .sorted()
                .joined(separator: ", ")
            windows.append(QuotaWindow(
                id: "gemini-\(name)",
                label: "\(name)（每日）",
                usedPercent: (1 - worst.remaining) * 100,
                windowMinutes: 24 * 60,
                resetsAt: worst.reset,
                note: modelNote.isEmpty ? nil : modelNote))
        }

        for quota in unknown.sorted(by: { $0.modelID < $1.modelID }).prefix(4) {
            windows.append(QuotaWindow(
                id: "gemini-\(quota.modelID)",
                label: quota.modelID,
                usedPercent: (1 - quota.remaining) * 100,
                windowMinutes: 24 * 60,
                resetsAt: quota.reset))
        }

        return windows
    }
}
