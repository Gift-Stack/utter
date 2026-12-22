import Foundation
import Observation

/// What the floating bar is showing right now.
@MainActor
@Observable
final class BarModel {
    static let shared = BarModel()

    enum Phase: Equatable {
        case idle
        case listening(handsFree: Bool, command: Bool)
        case processing(command: Bool)
    }

    struct Notice: Identifiable, Equatable {
        enum Kind: Equatable {
            case cancelled
            case noTextField(String)
            case answer(String)
            case learned([String])
            case message(String)
            case error(String)
        }

        let id = UUID()
        var kind: Kind
        var lifetime: TimeInterval

        static func == (a: Notice, b: Notice) -> Bool { a.id == b.id }
    }

    var phase: Phase = .idle
    var notice: Notice?
    var levels: [Float] = Array(repeating: 0, count: 14)
    var hidden = false
    var hiddenUntil: Date?
    var hovering = false
    var elapsed: TimeInterval = 0

    private var noticeTask: Task<Void, Never>?

    func push(level: Float) {
        levels.removeFirst()
        levels.append(level)
    }

    func resetLevels() { levels = Array(repeating: 0, count: levels.count) }

    func show(_ kind: Notice.Kind, for lifetime: TimeInterval) {
        let notice = Notice(kind: kind, lifetime: lifetime)
        self.notice = notice
        noticeTask?.cancel()
        noticeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(lifetime * 1_000_000_000))
            guard !Task.isCancelled else { return }
            while self.hovering { try? await Task.sleep(nanoseconds: 300_000_000) }
            if self.notice?.id == notice.id { self.notice = nil }
        }
    }

    func dismissNotice() {
        noticeTask?.cancel()
        notice = nil
    }
}
