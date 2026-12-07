import Foundation

public struct HTTPError: LocalizedError, Sendable {
    public let status: Int
    public let endpoint: String
    public let bodySnippet: String?
    public let retryAfterSeconds: TimeInterval?

    public init(
        status: Int,
        endpoint: String,
        bodySnippet: String? = nil,
        retryAfterSeconds: TimeInterval? = nil)
    {
        self.status = status
        self.endpoint = endpoint
        self.bodySnippet = bodySnippet
        self.retryAfterSeconds = retryAfterSeconds
    }

    public var errorDescription: String? {
        switch self.status {
        case 401: return L10n.t("登录凭据无效或已过期（HTTP 401）", "Invalid or expired credentials (HTTP 401)")
        case 403: return L10n.t("访问被拒绝（HTTP 403）", "Access denied (HTTP 403)")
        case 429: return L10n.t("请求过于频繁，已被限流（HTTP 429）", "Rate limited (HTTP 429)")
        case 500...599: return L10n.t("服务端暂时异常（HTTP \(self.status)）", "Service temporarily unavailable (HTTP \(self.status))")
        default: return L10n.t("请求失败（HTTP \(self.status)）", "Request failed (HTTP \(self.status))")
        }
    }

    public var diagnosticSummary: String {
        var lines = ["HTTP \(self.status) @ \(self.endpoint)"]
        if let retryAfterSeconds {
            lines.append("Retry-After: \(Int(retryAfterSeconds.rounded()))s")
        }
        if let bodySnippet, !bodySnippet.isEmpty {
            lines.append(bodySnippet)
        }
        return lines.joined(separator: "\n")
    }
}

public enum HTTP {
    /// Ephemeral session: no cookies, no disk cache, no credential storage.
    public static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    @discardableResult
    public static func send(
        _ url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 15) async throws -> (Data, HTTPURLResponse)
    {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.httpBody = body

        let (data, response) = try await self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(http.statusCode) else {
            let snippet = String(data: data.prefix(400), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let retryAfter = self.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"))
            throw HTTPError(
                status: http.statusCode,
                endpoint: url.absoluteString,
                bodySnippet: snippet,
                retryAfterSeconds: retryAfter)
        }
        return (data, http)
    }

    public static func parseRetryAfter(_ header: String?, now: Date = Date()) -> TimeInterval? {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(raw), seconds >= 0 {
            return seconds
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                return max(date.timeIntervalSince(now), 0)
            }
        }
        return nil
    }

    public static func json(
        _ url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        jsonBody: [String: Any]? = nil,
        timeout: TimeInterval = 15) async throws -> [String: Any]
    {
        var body: Data?
        var allHeaders = headers
        if let jsonBody {
            body = try JSONSerialization.data(withJSONObject: jsonBody)
            allHeaders["Content-Type"] = "application/json"
        }
        let (data, _) = try await self.send(url, method: method, headers: allHeaders, body: body, timeout: timeout)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QuotaParseError.invalidResponse("不是 JSON 对象")
        }
        return object
    }

    public static func formBody(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let pairs = fields.map { key, value -> String in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }
}

public func number(_ value: Any?) -> Double? {
    if let n = value as? NSNumber { return n.doubleValue }
    if let d = value as? Double { return d }
    if let i = value as? Int { return Double(i) }
    if let s = value as? String { return Double(s) }
    return nil
}

public func stringValue(_ value: Any?) -> String? {
    switch value {
    case let s as String: return s.isEmpty ? nil : s
    case let n as NSNumber: return n.stringValue
    default: return nil
    }
}
