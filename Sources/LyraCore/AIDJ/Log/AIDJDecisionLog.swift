import Foundation

// B1 owns this file. SCAFFOLD PLACEHOLDER: B1 writes JSONL to `directory` (one file per session),
// adds CSV export and offline metrics.

@MainActor
public final class AIDJDecisionLog: AIDJDecisionLogging {
    public let directory: URL
    public private(set) var decisions: [AIDJDecision] = []

    /// Default: ~/Library/Application Support/Lyra/ai_sessions
    public init(directory: URL = LyraPaths.applicationSupport.appendingPathComponent("ai_sessions", isDirectory: true)) {
        self.directory = directory
    }

    public func log(_ decision: AIDJDecision) { decisions.append(decision) }
}
