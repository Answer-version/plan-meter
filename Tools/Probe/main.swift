import Foundation

// Live probe: calls each provider once and prints the resulting snapshots.
// Useful for verifying endpoints and credentials without opening the menu bar UI.
// Build & run: ./scripts/probe.sh [claude|codex|gemini|antigravity ...]

let wanted = Set(CommandLine.arguments.dropFirst())
let providers: [any UsageProvider] = [
    ClaudeProvider(),
    CodexProvider(),
    GeminiProvider(),
    AntigravityProvider(),
].filter { wanted.isEmpty || wanted.contains($0.id.rawValue) }

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
encoder.dateEncodingStrategy = .iso8601

for provider in providers {
    let snapshot = await provider.fetch(now: Date())
    print("=== \(snapshot.id.rawValue) ===")
    if let data = try? encoder.encode(snapshot),
       let text = String(data: data, encoding: .utf8)
    {
        print(text)
    }
}
