import Foundation

public final class SnoozeController: @unchecked Sendable {
    private let nowProvider: @Sendable () -> Date
    public private(set) var state: SnoozeState = .active

    public init(nowProvider: @escaping @Sendable () -> Date = { Date() }) {
        self.nowProvider = nowProvider
    }

    @discardableResult
    public func snooze(for duration: SnoozeDuration) -> SnoozeState {
        if let seconds = duration.seconds {
            state = .snoozed(until: nowProvider().addingTimeInterval(seconds))
        } else {
            state = .snoozed(until: nil)
        }
        return state
    }

    @discardableResult
    public func resume() -> SnoozeState {
        state = .active
        return state
    }

    /// Returns true if an active timed snooze has just expired and transitioned back to `.active`.
    @discardableResult
    public func refresh() -> Bool {
        guard case .snoozed(let until) = state, let until else {
            return false
        }
        if nowProvider() >= until {
            state = .active
            return true
        }
        return false
    }

    public func remainingSeconds() -> TimeInterval? {
        guard case .snoozed(let until) = state else { return nil }
        guard let until else { return nil }
        return max(0, until.timeIntervalSince(nowProvider()))
    }

    public func remainingCompactLabel() -> String? {
        guard case .snoozed(let until) = state else { return nil }
        guard let until else { return "∞" }
        let seconds = max(0, Int(ceil(until.timeIntervalSince(nowProvider()))))
        if seconds >= 3600 {
            let hours = seconds / 3600
            let mins = (seconds % 3600) / 60
            return mins > 0 ? "\(hours)h\(mins)m" : "\(hours)h"
        }
        if seconds >= 60 {
            return "\(Int(ceil(Double(seconds) / 60.0)))m"
        }
        return "\(seconds)s"
    }
}
