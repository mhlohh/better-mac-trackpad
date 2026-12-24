import AppKit
import Darwin
import EdgeGestureCore
import Foundation
import IOKit

/// Fires crisp Force Touch trackpad haptics directly through `MultitouchSupport.framework`'s
/// `MTActuator` API (since `NSHapticFeedbackManager` is silent in background `LSUIElement` apps),
/// falling back to `NSHapticFeedbackManager` if no actuator is available.
@MainActor
public final class HapticsController {
    private static let frameworkPath =
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"

    private typealias MTActuatorCreateFromDeviceIDFn = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias MTActuatorOpenFn = @convention(c) (CFTypeRef) -> Int32
    private typealias MTActuatorCloseFn = @convention(c) (CFTypeRef) -> Int32
    private typealias MTActuatorActuateFn = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32

    private var handle: UnsafeMutableRawPointer?
    private var fnCreate: MTActuatorCreateFromDeviceIDFn?
    private var fnOpen: MTActuatorOpenFn?
    private var fnClose: MTActuatorCloseFn?
    private var fnActuate: MTActuatorActuateFn?
    private var actuator: CFTypeRef?

    private let cooldown: TimeInterval = 0.018
    private var lastFireTime: TimeInterval = 0

    public init() {
        setupActuator()
    }

    deinit {
        if let actuator, let fnClose {
            _ = fnClose(actuator)
        }
        if let handle {
            dlclose(handle)
        }
    }

    public func trigger(_ cue: HapticCue, enabled: Bool) {
        guard enabled else { return }

        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastFireTime) >= cooldown else { return }
        lastFireTime = now

        if actuator == nil {
            setupActuator()
        }

        if let actuator, let fnActuate {
            // Waveform ID 6 = crisp medium detent tick; ID 4 = firm endpoint bump.
            let actuationID: Int32 = (cue == .bound) ? 4 : 6
            let result = fnActuate(actuator, actuationID, 0, 0.0, 0.0)
            if result == 0 {
                return
            }
            // Re-open on next call if sleep/wake invalidated the handle.
            self.actuator = nil
        }

        let pattern: NSHapticFeedbackManager.FeedbackPattern = {
            switch cue {
            case .step:
                return .generic
            case .bound:
                return .levelChange
            }
        }()
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    private func setupActuator() {
        if handle == nil {
            guard let lib = dlopen(Self.frameworkPath, RTLD_NOW) else { return }
            handle = lib
            fnCreate = dlsym(lib, "MTActuatorCreateFromDeviceID").map {
                unsafeBitCast($0, to: MTActuatorCreateFromDeviceIDFn.self)
            }
            fnOpen = dlsym(lib, "MTActuatorOpen").map {
                unsafeBitCast($0, to: MTActuatorOpenFn.self)
            }
            fnClose = dlsym(lib, "MTActuatorClose").map {
                unsafeBitCast($0, to: MTActuatorCloseFn.self)
            }
            fnActuate = dlsym(lib, "MTActuatorActuate").map {
                unsafeBitCast($0, to: MTActuatorActuateFn.self)
            }
        }

        guard actuator == nil,
              let fnCreate,
              let fnOpen,
              let deviceID = findMultitouchDeviceID(),
              let created = fnCreate(deviceID)?.takeRetainedValue() else {
            return
        }

        if fnOpen(created) == 0 {
            actuator = created
        }
    }

    private func findMultitouchDeviceID() -> UInt64? {
        guard let matching = IOServiceMatching("AppleMultitouchDevice") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            if let prop = IORegistryEntryCreateCFProperty(
                service,
                "Multitouch ID" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? NSNumber {
                return prop.uint64Value
            }
        }
        return nil
    }
}
