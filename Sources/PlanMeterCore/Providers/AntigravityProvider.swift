import Foundation

public struct AntigravityCredentials: Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var idToken: String?
    public var email: String?
    public var expiresAt: Date?

    public static func load() -> AntigravityCredentials? {
        if let raw = ProcessInfo.processInfo.environment["PLANMETER_ANTIGRAVITY_CREDENTIALS_JSON"],
           let data = raw.data(using: .utf8),
           let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let credentials = self.parse(root)
        {
            return credentials
        }

        for (service, account) in [("gemini", "antigravity"), ("antigravity", "antigravity")] {
            if let data = KeychainReader.data(service: service, account: account),
               let credentials = self.parseData(data)
            {
                return credentials
            }
        }

        // Manual escape hatch if the Keychain prompt is denied permanently.
        let manual = NSHomeDirectory() + "/Library/Application Support/PlanMeter/antigravity_creds.json"
        if let root = FileReader.jsonDictionary(manual) {
            return self.parse(root)
        }
        return nil
    }

    static func parseData(_ data: Data) -> AntigravityCredentials? {
        var raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.hasPrefix("go-keyring-base64:") {
            let encoded = String(raw.dropFirst("go-keyring-base64:".count))
            guard let decoded = Data(base64Encoded: encoded),
                  let text = String(data: decoded, encoding: .utf8)
            else { return nil }
            raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = raw.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return self.parse(root)
    }

    static func parse(_ root: [String: Any]) -> AntigravityCredentials? {
        let token = (root["token"] as? [String: Any]) ?? root
        guard let accessToken = (token["access_token"] as? String) ?? (token["accessToken"] as? String),
              !accessToken.isEmpty
        else { return nil }

        let expiryRaw = token["expiry"] ?? token["expiry_date"] ?? token["expires_at"]
        let idToken = (token["id_token"] as? String) ?? (root["id_token"] as? String)
        let email = (root["id_token_email"] as? String)
            ?? idToken.flatMap { JWT.string($0, key: "email") }

        return AntigravityCredentials(
            accessToken: accessToken,
            refreshToken: (token["refresh_token"] as? String) ?? (token["refreshToken"] as? String),
            idToken: idToken,
            email: email,
            expiresAt: ISO8601.dateFromEpoch(expiryRaw))
    }

    public var needsRefresh: Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSinceNow < 120
    }

    public var hostedDomain: String? {
        self.idToken.flatMap { JWT.string($0, key: "hd") }
    }
}

public struct AntigravityProvider: UsageProvider {
    public let id: ProviderID = .antigravity

    public init() {}

    private static let userAgent: String = {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "amd64"
        #endif
        return "antigravity/hub/2.38.0 darwin/\(arch)"
    }()

    public func fetch(now: Date) async -> ProviderSnapshot {
        guard var credentials = AntigravityCredentials.load() else {
            return failureSnapshot(
                id: self.id,
                state: .needsLogin,
                message: "未找到 Antigravity 登录凭据（Keychain: gemini / antigravity）。\(loginHint(for: self.id))。",
                now: now)
        }

        let cacheKey = credentials.refreshToken.map { "antigravity:\($0)" }
        if let cacheKey, let cached = MemoryTokenCache.shared.token(forKey: cacheKey, now: now) {
            credentials.accessToken = cached
        } else if credentials.needsRefresh {
            do {
                credentials.accessToken = try await AntigravityOAuth.refresh(credentials, now: now)
            } catch {
                return failureSnapshot(
                    id: self.id,
                    state: .needsLogin,
                    message: "Antigravity 登录已过期且刷新失败。\(loginHint(for: self.id))。",
                    errorDetail: error.localizedDescription,
                    now: now)
            }
        }

        do {
            return try await Self.fetchWithToken(credentials.accessToken, credentials: credentials, now: now)
        } catch let error as HTTPError where error.status == 401 || error.status == 403 {
            // Try one refresh and retry once using the exact same fetch pipeline
            // (including tier fallback and per-model quota fallback).
            if let cacheKey { MemoryTokenCache.shared.invalidate(forKey: cacheKey) }
            if let refreshed = try? await AntigravityOAuth.refresh(credentials, now: now) {
                credentials.accessToken = refreshed
                if let retrySnapshot = try? await Self.fetchWithToken(refreshed, credentials: credentials, now: now) {
                    return retrySnapshot
                }
            }
            return failureSnapshot(
                id: self.id,
                state: .needsLogin,
                message: "Antigravity 凭据被拒绝（HTTP \(error.status)）。\(loginHint(for: self.id))。",
                errorDetail: error.diagnosticSummary,
                now: now)
        } catch let error as HTTPError where error.status == 429 {
            let cooldown = max(error.retryAfterSeconds ?? 300, 60)
            return failureSnapshot(
                id: self.id,
                state: .error,
                message: "Antigravity 接口正在限流（HTTP 429），将延后自动重试。",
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
        credentials: AntigravityCredentials,
        now: Date) async throws -> ProviderSnapshot
    {
        let status = try await Self.loadCodeAssist(accessToken: accessToken)
        let plan = Format.antigravityPlan(status.planName) ?? Format.antigravityPlan(Self.planFromTier(status.tierID))
        var windows = try await Self.fetchQuotaSummary(
            accessToken: accessToken,
            project: status.project)

        if windows.isEmpty {
            windows = try await Self.fetchModelQuota(
                accessToken: accessToken,
                project: status.project)
        }
        guard !windows.isEmpty else {
            throw QuotaParseError.missingFields("quota groups / buckets")
        }

        return ProviderSnapshot(
            id: .antigravity,
            plan: plan,
            account: credentials.email,
            state: .ok,
            windows: windows,
            updatedAt: now)
    }

    // MARK: - loadCodeAssist

    struct CodeAssistStatus {
        var project: String?
        var planName: String?
        var tierID: String?
    }

    static func loadCodeAssist(accessToken: String) async throws -> CodeAssistStatus {
        guard let url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist") else {
            throw QuotaParseError.invalidResponse("bad URL")
        }
        let json = try await HTTP.json(url, method: "POST", headers: [
            "Authorization": "Bearer \(accessToken)",
            "Accept": "application/json",
            "User-Agent": userAgent,
        ], jsonBody: [
            "metadata": [
                "ideType": "ANTIGRAVITY",
                "platform": "PLATFORM_UNSPECIFIED",
                "pluginType": "GEMINI",
            ],
        ])

        let project: String? = {
            if let value = json["cloudaicompanionProject"] as? String { return value }
            if let value = json["cloudaicompanionProject"] as? [String: Any] {
                return (value["id"] as? String) ?? (value["projectId"] as? String)
            }
            return nil
        }()
        let paid = json["paidTier"] as? [String: Any]
        let current = json["currentTier"] as? [String: Any]
        let plan = (paid?["name"] as? String)
            ?? (paid?["id"] as? String)
            ?? (current?["name"] as? String)

        return CodeAssistStatus(
            project: project,
            planName: plan,
            tierID: current?["id"] as? String)
    }

    static func planFromTier(_ tierID: String?) -> String? {
        switch tierID {
        case "standard-tier": return "Paid"
        case "free-tier": return "Free"
        case "legacy-tier": return "Legacy"
        default: return nil
        }
    }

    // MARK: - Quota summary

    static func fetchQuotaSummary(accessToken: String, project: String?) async throws -> [QuotaWindow] {
        guard let url = URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary") else {
            throw QuotaParseError.invalidResponse("bad URL")
        }
        let json = try await HTTP.json(url, method: "POST", headers: [
            "Authorization": "Bearer \(accessToken)",
            "Accept": "application/json",
            "User-Agent": userAgent,
        ], jsonBody: project.map { ["project": $0] } ?? [:], timeout: 8)
        return Self.parseQuotaSummary(json)
    }

    static func parseQuotaSummary(_ json: [String: Any]) -> [QuotaWindow] {
        // The response is wrapped differently across builds: root.groups,
        // root.response.groups, or root.summary.groups.
        func groups(in object: [String: Any]) -> [[String: Any]]? {
            if let groups = object["groups"] as? [[String: Any]] { return groups }
            for key in ["response", "summary"] {
                if let nested = object[key] as? [String: Any],
                   let groups = groups(in: nested) { return groups }
            }
            return nil
        }
        guard let groups = groups(in: json) else { return [] }

        var windows: [QuotaWindow] = []
        for (groupIndex, group) in groups.enumerated() {
            let groupName = (group["displayName"] as? String) ?? (group["name"] as? String) ?? "额度"
            let buckets = (group["buckets"] as? [[String: Any]])
                ?? (group["quotas"] as? [[String: Any]])
                ?? []
            for (bucketIndex, bucket) in buckets.enumerated() {
                if bucket["disabled"] as? Bool == true { continue }
                let remaining = number(bucket["remainingFraction"])
                    ?? number((bucket["remaining"] as? [String: Any])?["remainingFraction"])
                guard let remaining else { continue }

                let bucketName = (bucket["displayName"] as? String)
                    ?? (bucket["name"] as? String)
                    ?? (bucket["bucketId"] as? String)
                    ?? (bucket["id"] as? String)
                    ?? "额度"
                let windowText = (bucket["window"] as? String) ?? bucketName
                let minutes = Self.windowMinutes(windowText: windowText)
                let kind: String
                switch minutes {
                case 300: kind = "5 小时"
                case 7 * 24 * 60: kind = "每周"
                default: kind = bucketName
                }

                let groupKey = Self.groupKey(groupName, bucketID: bucket["bucketId"] as? String)
                windows.append(QuotaWindow(
                    id: "ag-\(groupIndex)-\(bucketIndex)",
                    label: "\(Self.groupLabel(groupName)) · \(kind)",
                    usedPercent: (1 - remaining) * 100,
                    windowMinutes: minutes,
                    resetsAt: ISO8601.date(bucket["resetTime"] as? String),
                    group: groupKey))
            }
        }

        let rank: (QuotaWindow) -> Int = { window in
            if window.windowMinutes == 300 { return 0 }
            if window.windowMinutes == 7 * 24 * 60 { return 1 }
            return 2
        }
        return windows.sorted { rank($0) < rank($1) }
    }

    static func groupKey(_ raw: String, bucketID: String?) -> String? {
        let lower = raw.lowercased()
        let bucket = (bucketID ?? "").lowercased()
        if lower.contains("gemini") || bucket.hasPrefix("gemini") { return "gemini" }
        if lower.contains("claude") || lower.contains("gpt") || bucket.hasPrefix("3p") { return "claude_gpt" }
        return nil
    }

    static func groupLabel(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("gemini") { return "Gemini" }
        if lower.contains("claude") || lower.contains("gpt") { return "Claude/GPT" }
        return raw
    }

    static func windowMinutes(windowText: String) -> Int? {
        let lower = windowText.lowercased()
        if lower.contains("week") { return 7 * 24 * 60 }
        if lower.contains("session") || lower.contains("5h") || lower.contains("5-hour") || lower.contains("five") {
            return 300
        }
        return nil
    }

    // MARK: - Per-model fallback

    static func fetchModelQuota(accessToken: String, project: String?) async throws -> [QuotaWindow] {
        guard let url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota") else {
            throw QuotaParseError.invalidResponse("bad URL")
        }
        let json = try await HTTP.json(url, method: "POST", headers: [
            "Authorization": "Bearer \(accessToken)",
            "Accept": "application/json",
            "User-Agent": userAgent,
        ], jsonBody: project.map { ["project": $0] } ?? [:], timeout: 8)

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
        return byModel.values
            .sorted { $0.modelID < $1.modelID }
            .prefix(6)
            .map { quota in
                QuotaWindow(
                    id: "ag-model-\(quota.modelID)",
                    label: quota.modelID,
                    usedPercent: (1 - quota.remaining) * 100,
                    windowMinutes: nil,
                    resetsAt: quota.reset)
            }
    }
}

// MARK: - OAuth refresh

public enum AntigravityOAuth {
    /// Public consumer client used by Antigravity's own sign-in flow.
    private static let consumerClientID = "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com"

    struct Client: Hashable {
        var id: String
        var secret: String
    }

    public static func refresh(_ credentials: AntigravityCredentials, now: Date = Date()) async throws -> String {
        guard let refreshToken = credentials.refreshToken, !refreshToken.isEmpty else {
            throw CredentialError.stale("没有 Antigravity refresh token")
        }
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else {
            throw QuotaParseError.invalidResponse("bad URL")
        }

        // Fast path: explicit environment override or cached client.
        var tried = Set<Client>()
        var lastError: Error = CredentialError.stale("没有可用的 Antigravity OAuth 客户端")

        func attempt(_ clients: [Client]) async -> String? {
            for client in clients where tried.insert(client).inserted {
                do {
                    let body = HTTP.formBody([
                        "client_id": client.id,
                        "client_secret": client.secret,
                        "refresh_token": refreshToken,
                        "grant_type": "refresh_token",
                    ])
                    let (data, _) = try await HTTP.send(url, method: "POST", headers: [
                        "Content-Type": "application/x-www-form-urlencoded",
                        "Accept": "application/json",
                    ], body: body, timeout: 12)
                    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let token = json["access_token"] as? String
                    else { throw QuotaParseError.missingFields("access_token") }
                    let expiresIn = number(json["expires_in"]) ?? 3600
                    MemoryTokenCache.shared.store(
                        token: token,
                        expiresIn: expiresIn,
                        forKey: "antigravity:\(refreshToken)",
                        now: now)
                    self.cacheClient(client)
                    return token
                } catch {
                    lastError = error
                }
            }
            return nil
        }

        if let envClient = self.environmentClient() {
            if let token = await attempt([envClient]) { return token }
            throw lastError
        }

        if let cached = self.loadCachedClient() {
            if let token = await attempt([cached]) { return token }
            // Cached client may have rotated after an app upgrade: fall through
            // to rediscovery instead of failing permanently.
        }

        let discovered = self.discoveredClients()
        if let token = await attempt(discovered) { return token }
        throw lastError
    }

    private static func environmentClient() -> Client? {
        guard let id = ProcessInfo.processInfo.environment["ANTIGRAVITY_OAUTH_CLIENT_ID"],
              let secret = ProcessInfo.processInfo.environment["ANTIGRAVITY_OAUTH_CLIENT_SECRET"],
              !id.isEmpty, !secret.isEmpty
        else { return nil }
        return Client(id: id, secret: secret)
    }

    private static func discoveredClients() -> [Client] {
        let (secrets, ids) = self.scanArtifacts()
        var clients: [Client] = []
        for secret in secrets {
            clients.append(Client(id: self.consumerClientID, secret: secret))
        }
        for id in ids where id != self.consumerClientID {
            for secret in secrets {
                clients.append(Client(id: id, secret: secret))
            }
        }
        return clients
    }

    private static var cacheURL: URL {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PlanMeter", isDirectory: true)
        return base.appendingPathComponent("antigravity-oauth-client.json")
    }

    private static func loadCachedClient() -> Client? {
        guard let root = FileReader.jsonDictionary(self.cacheURL.path),
              let id = root["client_id"] as? String,
              let secret = root["client_secret"] as? String
        else { return nil }
        return Client(id: id, secret: secret)
    }

    private static func cacheClient(_ client: Client) {
        let url = self.cacheURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let root: [String: Any] = ["client_id": client.id, "client_secret": client.secret]
        guard let data = try? JSONSerialization.data(withJSONObject: root) else { return }
        let tempURL = url.appendingPathExtension("tmp")
        if FileManager.default.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600])
        {
            _ = try? FileManager.default.replaceItemAt(url, withItemAt: tempURL)
        }
    }

    private static func artifactPaths() -> [String] {
        let home = NSHomeDirectory()
        let roots = ["/Applications", home + "/Applications"]
        var paths: [String] = []
        for root in roots {
            for app in ["Antigravity.app", "Gemini.app"] {
                let base = "\(root)/\(app)/Contents"
                paths.append("\(base)/Resources/bin/language_server")
                paths.append("\(base)/Resources/app.asar")
                paths.append("\(base)/Resources/app/out/main.js")
                paths.append("\(base)/MacOS/\(app.replacingOccurrences(of: ".app", with: ""))")
            }
        }
        return paths.filter { FileManager.default.fileExists(atPath: $0) }
    }

    /// Scans each installed binary/archive once in bounded 2 MB overlapping chunks
    /// so peak memory stays small even for 100 MB+ Electron bundles.
    private static func scanArtifacts() -> (secrets: [String], clientIDs: [String]) {
        guard let secretRegex = try? NSRegularExpression(pattern: #"GOCSPX-[A-Za-z0-9_-]{28}"#),
              let idRegex = try? NSRegularExpression(pattern: #"[0-9]+-[A-Za-z0-9_-]+\.apps\.googleusercontent\.com"#)
        else { return ([], []) }

        var seenSecrets = Set<String>()
        var secrets: [String] = []
        var seenIDs = Set<String>()
        var clientIDs: [String] = []

        let chunkSize = 2 * 1024 * 1024
        let overlap = 256

        for path in self.artifactPaths() {
            guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
                continue
            }
            defer { try? handle.close() }

            var tail = Data()
            while true {
                let chunk = (try? handle.read(upToCount: chunkSize)) ?? Data()
                if chunk.isEmpty { break }

                var window = Data()
                window.reserveCapacity(tail.count + chunk.count)
                window.append(tail)
                window.append(chunk)

                if let text = String(bytes: window, encoding: .isoLatin1) {
                    let nsRange = NSRange(location: 0, length: (text as NSString).length)
                    if secrets.count < 8 {
                        for match in secretRegex.matches(in: text, range: nsRange) {
                            let value = (text as NSString).substring(with: match.range)
                            if seenSecrets.insert(value).inserted {
                                secrets.append(value)
                                if secrets.count >= 8 { break }
                            }
                        }
                    }
                    if clientIDs.count < 6 {
                        for match in idRegex.matches(in: text, range: nsRange) {
                            let value = (text as NSString).substring(with: match.range)
                            if seenIDs.insert(value).inserted {
                                clientIDs.append(value)
                                if clientIDs.count >= 6 { break }
                            }
                        }
                    }
                }

                if secrets.count >= 8 && clientIDs.count >= 6 {
                    return (secrets, clientIDs)
                }

                tail = window.count > overlap ? Data(window.suffix(overlap)) : window
            }
        }
        return (secrets, clientIDs)
    }
}
