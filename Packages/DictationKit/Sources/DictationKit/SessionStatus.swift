import DictationStatusKit
import Foundation

public typealias DictationStatus = DictationStatusKit.DictationStatus

extension DictationStatus {
    public init(snapshot: FlowSnapshot, micOn: Bool, ending: Bool, now: Date) {
        self.init(
            sessionID: snapshot.sessionID,
            display: Self.display(phase: snapshot.phase, micOn: micOn, ending: ending),
            micOn: micOn,
            sessionStartedAt: snapshot.sessionStartedAt,
            dictationStartedAt: snapshot.sessionID == nil ? nil : snapshot.dictation?.startedAt,
            expiresAt: snapshot.expiresAt,
            language: snapshot.language,
            modelLabel: snapshot.modelLabel,
            message: snapshot.message,
            updatedAt: now)
    }

    public static func display(phase: FlowPhase, micOn: Bool, ending: Bool) -> Display {
        switch phase {
        case .off: return micOn ? .dictatingInApp : .off
        case _ where ending: return .ending
        case .starting: return .starting
        case .paused: return .paused
        case .ready: return micOn ? .ready : .paused
        case .listening: return micOn ? .listening : .paused
        case .transcribing: return micOn ? .transcribing : .paused
        }
    }

    public static func load(from paths: FlowPaths) -> Self? { load(at: paths.status) }

    public func write(to paths: FlowPaths) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = try encoder.encode(self)
        try FileManager.default.createDirectory(at: paths.status.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: paths.status, options: .atomic)
    }
}
