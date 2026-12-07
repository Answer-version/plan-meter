import Foundation

public enum CredentialError: LocalizedError, Sendable {
    case missing(String)
    case stale(String)

    public var errorDescription: String? {
        switch self {
        case let .missing(message): return message
        case let .stale(message): return message
        }
    }
}

public enum KeychainReader {
    /// Reads one item by service (and optional account). Returns nil when the
    /// item is absent or the user denies the access prompt.
    ///
    /// The `security` CLI is used with a timeout: on macOS it is often already
    /// trusted for items created by CLI tools, avoiding an in-process Keychain
    /// ACL dialog, and a timeout prevents a modal prompt from wedging a refresh.
    public static func data(service: String, account: String? = nil) -> Data? {
        self.cliData(service: service, account: account)
    }

    private static func cliData(service: String, account: String?) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        var arguments = ["find-generic-password", "-s", service]
        if let account, !account.isEmpty {
            arguments += ["-a", account]
        }
        arguments.append("-w")
        process.arguments = arguments

        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        // Drain stdout concurrently while the process runs so large outputs can
        // never fill the 64KB pipe buffer and deadlock waiting for exit.
        let lock = NSLock()
        var collected = Data()
        let readGroup = DispatchGroup()
        readGroup.enter()

        let readHandle = output.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            let data = readHandle.readDataToEndOfFile()
            lock.lock()
            collected = data
            lock.unlock()
            readGroup.leave()
        }

        do {
            try process.run()
        } catch {
            try? readHandle.close()
            return nil
        }

        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in semaphore.signal() }
        if semaphore.wait(timeout: .now() + 5) == .timedOut {
            if process.isRunning { process.terminate() }
            try? readHandle.close()
            _ = semaphore.wait(timeout: .now() + 1)
            return nil
        }

        _ = readGroup.wait(timeout: .now() + 2)
        guard process.terminationStatus == 0 else { return nil }

        lock.lock()
        var data = collected
        lock.unlock()
        while let last = data.last, last == 0x0A || last == 0x0D {
            data.removeLast()
        }
        return data.isEmpty ? nil : data
    }
}

/// Process-local in-memory OAuth access token cache so refreshed tokens are
/// reused across periodic polls without touching disk or hitting OAuth every
/// 5 minutes.
public final class MemoryTokenCache: @unchecked Sendable {
    private struct Entry {
        let token: String
        let expiresAt: Date
    }

    public static let shared = MemoryTokenCache()

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    private init() {}

    public func token(forKey key: String, now: Date = Date(), leeway: TimeInterval = 120) -> String? {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard let entry = self.entries[key], entry.expiresAt.timeIntervalSince(now) > leeway else {
            return nil
        }
        return entry.token
    }

    public func store(token: String, expiresIn: TimeInterval, forKey key: String, now: Date = Date()) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.entries[key] = Entry(token: token, expiresAt: now.addingTimeInterval(max(expiresIn, 60)))
    }

    public func invalidate(forKey key: String) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.entries.removeValue(forKey: key)
    }
}

public enum FileReader {
    public static func jsonDictionary(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: (path as NSString).expandingTildeInPath) else {
            return nil
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    public static func text(_ path: String) -> String? {
        try? String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8)
    }
}

/// Decodes a JWT payload (base64url) without verifying the signature. Used only
/// to read display metadata (email, plan) from tokens the vendor already issued
/// to this machine.
public enum JWT {
    public static func payload(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return json
    }

    public static func string(_ token: String, key: String) -> String? {
        payload(token)?[key] as? String
    }

    public static func nestedString(_ token: String, path: [String]) -> String? {
        var current: Any? = payload(token)
        for key in path {
            current = (current as? [String: Any])?[key]
        }
        return current as? String
    }
}

public enum ISO8601 {
    public static func date(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }

    public static func dateFromEpoch(_ value: Any?) -> Date? {
        if let number = value as? NSNumber {
            let raw = number.doubleValue
            // Codex uses seconds; some Google payloads use milliseconds.
            return Date(timeIntervalSince1970: raw > 10_000_000_000 ? raw / 1000 : raw)
        }
        if let int = value as? Int {
            let raw = Double(int)
            return Date(timeIntervalSince1970: raw > 10_000_000_000 ? raw / 1000 : raw)
        }
        if let string = value as? String {
            return self.date(string)
        }
        return nil
    }
}
