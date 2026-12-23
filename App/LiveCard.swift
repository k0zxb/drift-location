import ActivityKit
import Foundation

/// Keeps the Lock Screen card in step with the simulation. Updates sparingly, because iOS animates the rest by itself.
@MainActor
final class LiveCard {
    typealias State = DriftActivityAttributes.ContentState

    static var isOn: Bool { UserDefaults.standard.object(forKey: "lockScreen") as? Bool ?? true }

    private var activity: Activity<DriftActivityAttributes>?
    private var shown: State?
    private var shownAt = Date.distantPast
    private var hasFailed = false

    init() {
        // Left over from a run that iOS ended.
        Task {
            for old in Activity<DriftActivityAttributes>.activities where old.id != activity?.id {
                await old.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    func show(_ state: State) {
        guard Self.isOn, !hasFailed else { return end() }
        let content = ActivityContent(state: state, staleDate: .now.addingTimeInterval(180))
        guard let activity else {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            do {
                activity = try Activity.request(attributes: DriftActivityAttributes(), content: content)
                remember(state)
            } catch {
                hasFailed = true // Only possible from the foreground, or without the widget. Tried again next time.
            }
            return
        }
        guard needsUpdate(state) else { return }
        remember(state)
        Task { await activity.update(content) }
    }

    func end() {
        hasFailed = false
        shown = nil
        guard let ending = activity else { return }
        activity = nil
        Task { await ending.end(nil, dismissalPolicy: .immediate) }
    }

    private func remember(_ state: State) {
        shown = state
        shownAt = .now
    }

    private func needsUpdate(_ new: State) -> Bool {
        guard let shown else { return true }
        if shown.phase != new.phase || shown.title != new.title || shown.icon != new.icon || shown.accent != new.accent { return true }
        let age = Date.now.timeIntervalSince(shownAt)
        // Something moved the arrival time, such as a change of speed or a jump along the route.
        let shift = abs((shown.ends ?? .now).timeIntervalSince(new.ends ?? .now))
        return age > 20 || (age > 2 && new.phase != .paused && shift > 20)
    }
}
