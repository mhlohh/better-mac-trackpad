import Foundation
import ServiceManagement

/// Manages Launch at Login registration via `SMAppService.mainApp`.
@MainActor
public final class LaunchAtLoginManager {
    public init() {}

    public var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public func setEnabled(_ enabled: Bool) -> String? {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
            return nil
        } catch {
            return "Launch at Login requires running the bundled .app (\(error.localizedDescription))."
        }
    }
}
