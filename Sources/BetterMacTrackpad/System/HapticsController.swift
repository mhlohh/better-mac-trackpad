import AppKit
import EdgeGestureCore
import Foundation

/// Fires subtle Force Touch trackpad haptics on slider step crossings and endpoints.
@MainActor
public final class HapticsController {
    private let cooldown: TimeInterval = 0.035
    private var lastFireTime: TimeInterval = 0

    public init() {}

    public func trigger(_ cue: HapticCue, enabled: Bool) {
        guard enabled else { return }

        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastFireTime) >= cooldown else { return }
        lastFireTime = now

        let pattern: NSHapticFeedbackManager.FeedbackPattern = {
            switch cue {
            case .step:
                return .alignment
            case .bound:
                return .levelChange
            }
        }()

        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}
