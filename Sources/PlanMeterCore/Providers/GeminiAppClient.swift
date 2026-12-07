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
/// GraphQL endpoint.
public enum GeminiAppClient {
    private static let domain = "gemini.google.com"
    private static let querySignature = "2/dWbCvkVB0X16r9NPnxifeOAAqdCqMf0xeWvau9yPy7g="
    private static let variablesJSON =
        #"{"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"]},"workspaceRequest":{"recommendationsForSurfaceRequests":[]}}"#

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
        case noQuotaWindows(plan: String?)
        case invalid(String)
    }

    public static func fetch(cookie: String, now: Date = Date()) async -> ProviderSnapshot {
        let normalizedCookie = GeminiWebCredentials.normalizeCookieHeader(cookie)
        guard !normalizedCookie.isEmpty else {
            return failureSnapshot(
                id: .gemini,
                state: .needsLogin,
                message: "尚未登录 Gemini App。点击下方「登录 Gemini App」即可读取额度。",
                now: now)
        }

        // A denied default Google account and a dead session share gRPC status 7/16;
        // try default + /u/1../u/3 within the same cookie jar before rejecting.
        for prefix in ["", "/u/1", "/u/2", "/u/3"] {
            guard let url = self.buildQueryURL(accountPrefix: prefix) else {
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: "Gemini App 请求地址构造失败。",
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
                    message: "无法连接 Gemini App：\(error.localizedDescription)",
                    now: now)
            }

            if (300..<400).contains(http.statusCode) {
                let location = http.value(forHTTPHeaderField: "Location") ?? ""
                let lower = location.lowercased()
                if lower.contains("google.com/sorry") {
                    return failureSnapshot(
                        id: .gemini,
                        state: .error,
                        message: "Google 需要人机验证。请点击「登录 Gemini App」在页面中完成验证后重试。",
                        errorDetail: "HTTP \(http.statusCode) -> google.com/sorry",
                        now: now)
                }
                if lower.hasPrefix("https://accounts.google.com") {
                    return failureSnapshot(
                        id: .gemini,
                        state: .needsLogin,
                        message: "Gemini App 登录已失效，请重新登录。",
                        now: now)
                }
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: "Gemini App 返回异常重定向（HTTP \(http.statusCode)）。",
                    errorDetail: "HTTP \(http.statusCode) Location: \(location.prefix(120))",
                    now: now)
            }

            if http.statusCode == 401 || http.statusCode == 403 {
                return failureSnapshot(
                    id: .gemini,
                    state: .needsLogin,
                    message: "Gemini App 登录已失效（HTTP \(http.statusCode)），请重新登录。",
                    now: now)
            }

            if http.statusCode == 429 {
                let cooldown = max(HTTP.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"), now: now) ?? 300, 60)
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: "Gemini App 额度接口正在限流（HTTP 429），将延后自动重试。",
                    retryAfter: now.addingTimeInterval(cooldown),
                    now: now)
            }

            if http.statusCode >= 500 {
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: "Gemini App 服务暂时不可用（HTTP \(http.statusCode)）。",
                    now: now)
            }

            guard http.statusCode == 200 else {
                let snippet = String(data: data.prefix(240), encoding: .utf8)
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: "Gemini App 请求失败（HTTP \(http.statusCode)）。",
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
                    message: "Gemini App 登录已失效，请点击「登录 Gemini App」重新登录。",
                    now: now)
            case let .noQuotaWindows(plan):
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: "当前 Google 账号未返回 Gemini App 额度窗口（可能是免费档或暂未开通）。",
                    plan: plan,
                    now: now)
            case let .invalid(detail):
                return failureSnapshot(
                    id: .gemini,
                    state: .error,
                    message: "Gemini App 响应格式无法解析。",
                    errorDetail: detail,
                    now: now)
            }
        }

        return failureSnapshot(
            id: .gemini,
            state: .needsLogin,
            message: "Gemini App 登录已失效或当前账号无权读取额度，请重新登录。",
            now: now)
    }

    static func buildQueryURL(accountPrefix: String) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let sig = self.querySignature.addingPercentEncoding(withAllowedCharacters: allowed),
              let vars = self.variablesJSON.addingPercentEncoding(withAllowedCharacters: allowed)
        else { return nil }
        let raw = "https://\(self.domain)\(accountPrefix)/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery"
            + "?query_signature=\(sig)&variables=\(vars)"
        return URL(string: raw)
    }

    /// Parses the `)]}'` + JSON array returned by `GEMINI_WEB_GRAPHQL/executeQuery`.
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
            return .invalid("缺少 data.viewer 字段")
        }

        if dataObj["viewer"] is NSNull {
            return .signedOut
        }

        guard let viewer = dataObj["viewer"] as? [String: Any] else {
            return .invalid("data.viewer 不是对象")
        }

        let rpcs = viewer["rpcs"] as? [String: Any]
        let rawUsage = rpcs?["getUsageInfo"]

        if rawUsage == nil || rawUsage is NSNull {
            let errors = (entry["errors"] as? [[String: Any]]) ?? []
            let usageErrors = errors.filter { error in
                guard let path = error["path"] as? [String] else { return false }
                return path == ["viewer", "rpcs", "getUsageInfo"]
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

        guard let usage = rawUsage as? [String: Any],
              let pools = usage["pools"] as? [[String: Any]]
        else {
            return .invalid("getUsageInfo.pools 缺失")
        }

        let plan = self.parseSubscriptionTier(usage["subscriptionTier"] as? String)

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
}
