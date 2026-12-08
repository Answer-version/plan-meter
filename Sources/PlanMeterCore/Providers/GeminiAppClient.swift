import Foundation

public enum GeminiWebCredentials {
    public static var manualCookieURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PlanMeter", isDirectory: true)
            .appendingPathComponent("gemini-web-cookie.txt")
    }

    /// Reads an optional manual cookie header from environment or Application Support.
    public static func loadFallbackCookie() -> String? {
        if let env = ProcessInfo.processInfo.environment["PLANMETER_GEMINI_WEB_COOKIE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty
        {
            return self.normalizeCookieHeader(env)
        }
        if let text = FileReader.text(self.manualCookieURL.path)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty
        {
            return self.normalizeCookieHeader(text)
        }
        return nil
    }

    public static func saveManualCookie(_ raw: String) {
        let normalized = self.normalizeCookieHeader(raw)
        let url = self.manualCookieURL
        if normalized.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(normalized.utf8)
        let tempURL = url.appendingPathExtension("tmp")
        if FileManager.default.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600])
        {
            _ = try? FileManager.default.replaceItemAt(url, withItemAt: tempURL)
        }
    }

    public static func clearManualCookie() {
        try? FileManager.default.removeItem(at: self.manualCookieURL)
    }

    public static func normalizeCookieHeader(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("cookie:") {
            cleaned = String(cleaned.dropFirst("cookie:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        cleaned = cleaned
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        return cleaned
    }
}

/// Fetches consumer Gemini App quotas (5-hour and weekly windows shared across
/// gemini.google.com and Gemini.app for macOS) using the `UsagePageQuery`
/// GraphQL endpoint, with automatic self-healing persisted-query signature
/// discovery if Google rotates the frontend schema.
public enum GeminiAppClient {
    private static let domain = "gemini.google.com"
    private static let defaultQuerySignature = "2/5lDNmBrHIZkSoin7wYb4bP/STTnKMgWgTsrorauoKeg="
    private static let cachedSignatureKey = "planmeter.geminiUsageQuerySignature"
    private static let variablesJSON =
        #"{"includeUsageLimits":true,"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"]},"workspaceRequest":{"recommendationsForSurfaceRequests":[]}}"#

    private static let safariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void)
        {
            completionHandler(nil)
        }
    }

    private static let delegate = NoRedirectDelegate()

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }()

    public enum ParseOutcome: Equatable, Sendable {
        case ok(plan: String?, windows: [QuotaWindow])
        case tryNextAccount
        case signedOut
        case staleSignature(String)
        case noQuotaWindows(plan: String?)
        case invalid(String)
    }

    public static func fetch(cookie: String, now: Date = Date()) async -> ProviderSnapshot {
        let signature = self.activeQuerySignature()
        let first = await self.fetch(cookie: cookie, signature: signature, now: now)
        if first.state == .error,
           first.errorDetail?.hasPrefix("STALE_SIGNATURE:") == true,
           let discovered = await self.discoverLatestQuerySignature(),
           discovered != signature
        {
            UserDefaults.standard.set(discovered, forKey: self.cachedSignatureKey)
            return await self.fetch(cookie: cookie, signature: discovered, now: now)
        }
        return first
    }

    private static func activeQuerySignature() -> String {
        if let saved = UserDefaults.standard.string(forKey: self.cachedSignatureKey),
           saved.hasPrefix("2/"), saved.count >= 24
        {
            return saved
        }
        return self.defaultQuerySignature
    }

    private static func fetch(cookie: String, signature: String, now: Date) async -> ProviderSnapshot {
        let normalizedCookie = GeminiWebCredentials.normalizeCookieHeader(cookie)
        guard !normalizedCookie.isEmpty else {
            return failureSnapshot(
                id: .gemini,
                state: .needsLogin,
                message: L10n.t(
                    "尚未登录 Gemini App。点击下方「登录 Gemini App」即可读取额度。",
                    "Not signed in to Gemini App. Click Sign in to load quotas."),
                now: now)
        }

        // A denied default Google account and a dead session share gRPC status 7/16;
        // try default + /u/1../u/3 within the same cookie jar before rejecting.
        for prefix in ["", "/u/1", "/u/2", "/u/3"] {
            guard let url = self.buildQueryURL(accountPrefix: prefix, signature: signature) else {
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: L10n.t("Gemini App 请求地址构造失败。", "Failed to build Gemini App request URL."),
                    now: now)
            }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 15
            request.setValue(normalizedCookie, forHTTPHeaderField: "Cookie")
            request.setValue("https://\(self.domain)/usage", forHTTPHeaderField: "Referer")
            request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            request.setValue(self.safariUserAgent, forHTTPHeaderField: "User-Agent")

            let data: Data
            let http: HTTPURLResponse
            do {
                let (respData, resp) = try await self.session.data(for: request)
                guard let httpResp = resp as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                data = respData
                http = httpResp
            } catch {
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: L10n.t(
                        "无法连接 Gemini App：\(error.localizedDescription)",
                        "Cannot reach Gemini App: \(error.localizedDescription)"),
                    now: now)
            }

            if (300..<400).contains(http.statusCode) {
                let location = http.value(forHTTPHeaderField: "Location") ?? ""
                let lower = location.lowercased()
                if lower.contains("google.com/sorry") {
                    return failureSnapshot(
                        id: .gemini,
                        state: .error,
                        message: L10n.t(
                            "Google 需要人机验证。请点击「登录 Gemini App」在页面中完成验证后重试。",
                            "Google requires browser verification. Click Sign in to Gemini App and verify."),
                        errorDetail: "HTTP \(http.statusCode) -> google.com/sorry",
                        now: now)
                }
                if lower.hasPrefix("https://accounts.google.com") {
                    return failureSnapshot(
                        id: .gemini,
                        state: .needsLogin,
                        message: L10n.t("Gemini App 登录已失效，请重新登录。", "Gemini App session expired. Please sign in again."),
                        now: now)
                }
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: L10n.t("Gemini App 返回异常重定向（HTTP \(http.statusCode)）。", "Unexpected redirect from Gemini App (HTTP \(http.statusCode))."),
                    errorDetail: "HTTP \(http.statusCode) Location: \(location.prefix(120))",
                    now: now)
            }

            if http.statusCode == 401 || http.statusCode == 403 {
                return failureSnapshot(
                    id: .gemini,
                    state: .needsLogin,
                    message: L10n.t(
                        "Gemini App 登录已失效（HTTP \(http.statusCode)），请重新登录。",
                        "Gemini App session rejected (HTTP \(http.statusCode)). Please sign in again."),
                    now: now)
            }

            if http.statusCode == 429 {
                let cooldown = max(HTTP.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"), now: now) ?? 300, 60)
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: L10n.t(
                        "Gemini App 额度接口正在限流（HTTP 429），将延后自动重试。",
                        "Gemini App rate limited (HTTP 429). Retrying later."),
                    retryAfter: now.addingTimeInterval(cooldown),
                    now: now)
            }

            if http.statusCode >= 500 {
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: L10n.t(
                        "Gemini App 服务暂时不可用（HTTP \(http.statusCode)）。",
                        "Gemini App temporarily unavailable (HTTP \(http.statusCode))."),
                    now: now)
            }

            guard http.statusCode == 200 else {
                let snippet = String(data: data.prefix(240), encoding: .utf8)
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: L10n.t("Gemini App 请求失败（HTTP \(http.statusCode)）。", "Gemini App request failed (HTTP \(http.statusCode))."),
                    errorDetail: snippet,
                    now: now)
            }

            switch self.parseWebUsageResponse(data) {
            case let .ok(plan, windows):
                return ProviderSnapshot(
                    id: .gemini,
                    name: "Gemini App",
                    plan: plan,
                    state: .ok,
                    windows: windows,
                    updatedAt: now)
            case .tryNextAccount:
                continue
            case .signedOut:
                return failureSnapshot(
                    id: .gemini,
                    state: .needsLogin,
                    message: L10n.t(
                        "Gemini App 登录已失效，请点击「登录 Gemini App」重新登录。",
                        "Gemini App session expired. Click Sign in to Gemini App."),
                    now: now)
            case let .staleSignature(detail):
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: L10n.t(
                        "Gemini App 接口查询签名已更新，正在尝试自动适配。",
                        "Gemini App query signature changed."),
                    errorDetail: "STALE_SIGNATURE: \(detail)",
                    now: now)
            case let .noQuotaWindows(plan):
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: L10n.t(
                        "当前 Google 账号未返回 Gemini App 额度窗口（可能是免费档或暂未开通）。",
                        "No Gemini App quota windows returned for this Google account."),
                    plan: plan,
                    now: now)
            case let .invalid(detail):
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: L10n.t("Gemini App 响应格式无法解析。", "Unable to parse Gemini App response."),
                    errorDetail: detail,
                    now: now)
            }
        }

        return failureSnapshot(
            id: .gemini,
            state: .needsLogin,
            message: L10n.t(
                "Gemini App 登录已失效或当前账号无权读取额度，请重新登录。",
                "Gemini App session expired or account lacks quota access. Please sign in again."),
            now: now)
    }

    static func buildQueryURL(accountPrefix: String, signature: String = defaultQuerySignature) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let sig = signature.addingPercentEncoding(withAllowedCharacters: allowed),
              let vars = self.variablesJSON.addingPercentEncoding(withAllowedCharacters: allowed)
        else { return nil }
        let raw = "https://\(self.domain)\(accountPrefix)/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery"
            + "?query_signature=\(sig)&variables=\(vars)"
        return URL(string: raw)
    }

    /// Parses the `)]}'` + JSON array returned by `GEMINI_WEB_GRAPHQL/executeQuery`.
    /// Supports both legacy (`viewer.rpcs.getUsageInfo`) and current
    /// (`viewer.if_can_see_usage_limits.rpcs.getUsageInfo`) response shapes.
    public static func parseWebUsageResponse(_ data: Data) -> ParseOutcome {
        guard var text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty
        else {
            return .invalid("空响应")
        }

        if text.hasPrefix("<") {
            return .signedOut
        }

        if text.hasPrefix(")]}'") {
            text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let cleanData = text.data(using: .utf8),
              let results = try? JSONSerialization.jsonObject(with: cleanData) as? [Any]
        else {
            return .invalid("不是 JSON 数组：\(text.prefix(180))")
        }

        // Check for GraphQL schema validation error (rotated persisted query signature).
        for element in results {
            guard let dict = element as? [String: Any],
                  let errors = dict["errors"] as? [[String: Any]]
            else { continue }
            for error in errors {
                let errorType = (error["errorType"] as? String) ?? ""
                let msg = (error["message"] as? String) ?? ""
                let ext = error["extensions"] as? [String: Any]
                let status = ext?["status"] as? [String: Any]
                let code = number(status?["code"]).map(Int.init)
                if errorType == "VALIDATION_ERROR"
                    || code == 3
                    || msg.localizedCaseInsensitiveContains("field does not exist")
                    || msg.localizedCaseInsensitiveContains("query not found")
                {
                    return .staleSignature(msg.isEmpty ? errorType : msg)
                }
            }
        }

        var viewerEntry: [String: Any]?
        for element in results {
            guard let dict = element as? [String: Any],
                  let dataObj = dict["data"] as? [String: Any],
                  dataObj.keys.contains("viewer")
            else { continue }
            viewerEntry = dict
            break
        }

        guard let entry = viewerEntry,
              let dataObj = entry["data"] as? [String: Any]
        else {
            return .invalid("缺少 data.viewer 字段：\(text.prefix(160))")
        }

        if dataObj["viewer"] is NSNull {
            return .signedOut
        }

        guard let viewer = dataObj["viewer"] as? [String: Any] else {
            return .invalid("data.viewer 不是对象")
        }

        // New schema reports unauthenticated sessions via viewer.status.rejectionReason.
        if let statusObj = viewer["status"] as? [String: Any],
           let rejection = (statusObj["rejectionReason"] as? String)?.uppercased(),
           rejection == "UNAUTHENTICATED"
        {
            return .signedOut
        }

        // Locate `getUsageInfo` recursively so future `if_*` wrappers stay compatible.
        let usage = self.findUsageInfo(in: viewer)

        guard let usage else {
            let errors = (entry["errors"] as? [[String: Any]]) ?? []
            let usageErrors = errors.filter { error in
                guard let path = error["path"] as? [String] else { return false }
                return path.last == "getUsageInfo"
            }
            if !usageErrors.isEmpty,
               usageErrors.allSatisfy({ error in
                   let ext = error["extensions"] as? [String: Any]
                   let status = ext?["status"] as? [String: Any]
                   let code = number(status?["code"]).map(Int.init)
                   return code == 7 || code == 16
               })
            {
                return .tryNextAccount
            }
            return .invalid("getUsageInfo 为空且未匹配权限切换错误")
        }

        guard let pools = usage["pools"] as? [[String: Any]] else {
            return .invalid("getUsageInfo.pools 缺失")
        }

        let plan = self.parseSubscriptionTier(usage["subscriptionTier"] as? String)
            ?? self.parseAccountAttributeTier(viewer["status"] as? [String: Any])

        func makeWindow(poolType: String, id: String, label: String, minutes: Int) -> QuotaWindow? {
            guard let pool = pools.first(where: { ($0["poolType"] as? String) == poolType }),
                  let fraction = number(pool["percentageUsed"]),
                  fraction.isFinite, fraction >= 0
            else { return nil }

            let gxu = pool["gxu"] as? [String: Any]
            let resetsAt = ISO8601.date(gxu?["windowRefreshesAt"] as? String)
            return QuotaWindow(
                id: id,
                label: label,
                usedPercent: min(100, fraction * 100),
                windowMinutes: minutes,
                resetsAt: resetsAt)
        }

        var windows: [QuotaWindow] = []
        if let fiveHour = makeWindow(poolType: "GXU_FIVE_HOURLY", id: "gemini-app-5h", label: "5 小时窗口", minutes: 300) {
            windows.append(fiveHour)
        }
        if let weekly = makeWindow(poolType: "GXU_WEEKLY", id: "gemini-app-weekly", label: "每周额度", minutes: 10_080) {
            windows.append(weekly)
        }

        guard !windows.isEmpty else {
            return .noQuotaWindows(plan: plan)
        }

        return .ok(plan: plan, windows: windows)
    }

    private static func findUsageInfo(in node: [String: Any], depth: Int = 0) -> [String: Any]? {
        guard depth <= 6 else { return nil }
        if let direct = node["getUsageInfo"] as? [String: Any] {
            return direct
        }
        // Prefer deterministic lookup order: rpcs -> if_can_see_usage_limits -> others.
        let priorityKeys = ["rpcs", "if_can_see_usage_limits", "if_extra_usage_enabled"]
        for key in priorityKeys {
            if let child = node[key] as? [String: Any],
               let found = self.findUsageInfo(in: child, depth: depth + 1)
            {
                return found
            }
        }
        for (key, value) in node where !priorityKeys.contains(key) {
            if let child = value as? [String: Any],
               let found = self.findUsageInfo(in: child, depth: depth + 1)
            {
                return found
            }
        }
        return nil
    }

    static func parseSubscriptionTier(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let upper = raw.uppercased()
        if upper == "TIER1" || upper.contains("PRO") { return "Google AI Pro" }
        if upper == "TIER2" || upper.contains("ULTRA") { return "Google AI Ultra" }
        if upper.contains("PLUS") { return "Google AI Plus" }
        if upper == "TIER0" || upper.contains("FREE") { return "Free" }
        return nil
    }

    private static func parseAccountAttributeTier(_ status: [String: Any]?) -> String? {
        guard let attrs = status?["accountAttributes"] as? [String: Any] else { return nil }
        if attrs["isTier2ConsumerAccount"] as? Bool == true { return "Google AI Ultra" }
        if attrs["isTier1ConsumerAccount"] as? Bool == true { return "Google AI Pro" }
        return nil
    }

    // MARK: - Self-healing public query_signature discovery

    /// Extracts the current `UsagePageQuery` persisted query ID from Google's
    /// public `gemini.google.com/usage` islands JS bundle so PlanMeter heals
    /// automatically when Google rotates the GraphQL schema.
    static func discoverLatestQuerySignature() async -> String? {
        guard let usagePageURL = URL(string: "https://\(self.domain)/usage"),
              let html = await self.fetchPublicText(usagePageURL),
              let islandsURLString = self.firstRegexMatch(
                  in: html,
                  pattern: #"https://www\.gstatic\.com/bg3/boq-bard-web/islands/assets/islands-[A-Za-z0-9_-]+\.js"#),
              let islandsURL = URL(string: islandsURLString),
              let islandsJS = await self.fetchPublicText(islandsURL),
              let usageChunk = self.firstRegexMatch(
                  in: islandsJS,
                  pattern: #"usage-[A-Za-z0-9_-]+\.js"#)
        else { return nil }

        let base = "https://www.gstatic.com/bg3/boq-bard-web/islands/assets/"
        guard let usageURL = URL(string: base + usageChunk),
              let usageJS = await self.fetchPublicText(usageURL)
        else { return nil }

        if let direct = self.extractUsagePageQuerySignature(from: usageJS) {
            return direct
        }

        // UsagePageQuery params usually live in one of the small `shared-*.js` imports.
        let sharedChunks = self.allRegexMatches(in: usageJS, pattern: #"shared-[A-Za-z0-9_-]+\.js"#)
        for chunk in sharedChunks.prefix(10) {
            guard let chunkURL = URL(string: base + chunk),
                  let chunkJS = await self.fetchPublicText(chunkURL)
            else { continue }
            if let found = self.extractUsagePageQuerySignature(from: chunkJS) {
                return found
            }
        }
        return nil
    }

    public static func extractUsagePageQuerySignature(from js: String) -> String? {
        let pattern = #"id\s*:\s*['"`](2/[A-Za-z0-9+/=_-]{20,})['"`].{0,160}?name\s*:\s*['"`]UsagePageQuery['"`]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(location: 0, length: (js as NSString).length)
        guard let match = regex.firstMatch(in: js, range: range), match.numberOfRanges >= 2 else {
            return nil
        }
        return (js as NSString).substring(with: match.range(at: 1))
    }

    private static func fetchPublicText(_ url: URL) async -> String? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue(self.safariUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await HTTP.session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func firstRegexMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(location: 0, length: (text as NSString).length)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return (text as NSString).substring(with: match.range)
    }

    private static func allRegexMatches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(location: 0, length: (text as NSString).length)
        var seen = Set<String>()
        var results: [String] = []
        for match in regex.matches(in: text, range: range) {
            let value = (text as NSString).substring(with: match.range)
            if seen.insert(value).inserted {
                results.append(value)
            }
        }
        return results
    }
}
