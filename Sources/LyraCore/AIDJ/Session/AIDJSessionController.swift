import Foundation

// B5 owns this file. SCAFFOLD PLACEHOLDER: B5 implements the session loop, co-pilot proposals, notes and feedback.

public enum AIDJPhase: Sendable, Equatable {
    case off
    /// Finding and ranking songs before the first one plays.
    case warmingUp(String)
    case playing
    case failed(String)
}

@MainActor
public final class AIDJSessionController: ObservableObject {
    @Published public private(set) var phase: AIDJPhase = .off
    public private(set) weak var host: (any AIDJHost)?
    public let dependencies: AIDJDependencies

    public init(host: any AIDJHost, dependencies: AIDJDependencies) {
        self.host = host
        self.dependencies = dependencies
    }

    public var isActive: Bool { phase != .off }

    public func start(_ request: AIDJSessionRequest) {}
    public func stop() { phase = .off }
    public func send(_ feedback: AIDJFeedback, videoID: String? = nil) {}
}
