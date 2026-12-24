import CoreGraphics
import Darwin
import EdgeGestureCore
import Foundation

/// Status snapshot for built-in Apple Silicon display brightness control.
public struct DisplayBrightnessStatus: Sendable {
    public let isAvailable: Bool
    public let brightness: Double
    public let reason: String?
}

/// Controls the built-in MacBook display brightness using `DisplayServices.framework`,
/// loaded dynamically at runtime via `dlopen`/`dlsym`.
public final class BrightnessController {
    private static let frameworkPath =
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"

    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private var handle: UnsafeMutableRawPointer?
    private var fnGetBrightness: GetBrightnessFn?
    private var fnSetBrightness: SetBrightnessFn?
    private var cachedBuiltInID: CGDirectDisplayID?

    public init() {
        loadFramework()
    }

    deinit {
        if let handle {
            dlclose(handle)
        }
    }

    public func status() -> DisplayBrightnessStatus {
        guard fnGetBrightness != nil, fnSetBrightness != nil else {
            return DisplayBrightnessStatus(
                isAvailable: false,
                brightness: 0,
                reason: "DisplayServices unavailable"
            )
        }
        guard let displayID = builtInDisplayID() else {
            return DisplayBrightnessStatus(
                isAvailable: false,
                brightness: 0,
                reason: "No active built-in display"
            )
        }
        guard let value = readBrightness(on: displayID) else {
            cachedBuiltInID = nil
            return DisplayBrightnessStatus(
                isAvailable: false,
                brightness: 0,
                reason: "Brightness read failed"
            )
        }
        return DisplayBrightnessStatus(isAvailable: true, brightness: Double(value), reason: nil)
    }

    public func currentBrightness() -> Double? {
        guard let displayID = builtInDisplayID(),
              let value = readBrightness(on: displayID) else {
            cachedBuiltInID = nil
            return nil
        }
        return Double(value)
    }

    /// Applies a relative brightness delta and returns the resulting clamped level (`0...1`),
    /// or `nil` if no controllable built-in display is available.
    @discardableResult
    public func adjust(by delta: Double) -> Double? {
        guard let displayID = builtInDisplayID(),
              let current = readBrightness(on: displayID) else {
            cachedBuiltInID = nil
            return nil
        }
        let target = Float(EdgeSettings.clamp(Double(current) + delta, min: 0.0, max: 1.0))
        guard setBrightness(target, on: displayID) else {
            cachedBuiltInID = nil
            return nil
        }
        return Double(target)
    }

    /// Fast-path write when the caller already tracks the current brightness during a slide.
    @discardableResult
    public func setBrightnessFast(_ value: Double) -> Double? {
        guard let displayID = builtInDisplayID() else { return nil }
        let target = Float(EdgeSettings.clamp(value, min: 0.0, max: 1.0))
        guard setBrightness(target, on: displayID) else {
            cachedBuiltInID = nil
            return nil
        }
        return Double(target)
    }

    @discardableResult
    public func setBrightness(_ value: Double) -> Bool {
        guard let displayID = builtInDisplayID() else { return false }
        let clamped = Float(EdgeSettings.clamp(value, min: 0.0, max: 1.0))
        return setBrightness(clamped, on: displayID)
    }

    private func loadFramework() {
        guard let lib = dlopen(Self.frameworkPath, RTLD_NOW) else {
            return
        }
        handle = lib
        if let getSym = dlsym(lib, "DisplayServicesGetBrightness") {
            fnGetBrightness = unsafeBitCast(getSym, to: GetBrightnessFn.self)
        }
        if let setSym = dlsym(lib, "DisplayServicesSetBrightness") {
            fnSetBrightness = unsafeBitCast(setSym, to: SetBrightnessFn.self)
        }
    }

    private func builtInDisplayID() -> CGDirectDisplayID? {
        if let cachedBuiltInID, CGDisplayIsBuiltin(cachedBuiltInID) != 0 {
            return cachedBuiltInID
        }
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var displayCount: UInt32 = 0
        let err = CGGetActiveDisplayList(UInt32(displayIDs.count), &displayIDs, &displayCount)
        guard err == .success else { return nil }

        for index in 0..<Int(displayCount) {
            let id = displayIDs[index]
            if CGDisplayIsBuiltin(id) != 0 {
                cachedBuiltInID = id
                return id
            }
        }
        return nil
    }

    private func readBrightness(on displayID: CGDirectDisplayID) -> Float? {
        guard let fnGetBrightness else { return nil }
        var level: Float = 0
        let result = fnGetBrightness(displayID, &level)
        guard result == 0, level.isFinite else {
            return nil
        }
        return level
    }

    private func setBrightness(_ value: Float, on displayID: CGDirectDisplayID) -> Bool {
        guard let fnSetBrightness else { return false }
        return fnSetBrightness(displayID, value) == 0
    }
}
