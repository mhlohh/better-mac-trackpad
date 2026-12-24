import AppKit
import Darwin
import EdgeGestureCore
import Foundation

/// Runtime verification state for the undocumented `MTTouch` struct byte layout.
public enum TouchLayoutStatus: String, Sendable {
    case unknown
    case assumed
    case validated
    case failed
}

/// Snapshot of trackpad hardware and private framework health shown in the popover and `--diagnose`.
public struct TrackpadDiagnostics: Sendable {
    public let frameworkLoaded: Bool
    public let deviceCount: Int
    public let builtInDeviceCount: Int
    public let isRunning: Bool
    public let layoutStatus: TouchLayoutStatus
    public let framesProcessed: UInt64
    public let lastError: String?
}

/// Dynamically loads Apple's private `MultitouchSupport.framework` via `dlopen`/`dlsym`
/// to stream raw normalized single/multi-finger contact frames from the built-in trackpad.
///
/// Key Apple Silicon safeguards:
/// - Does not link privately at compile time; avoids PAC/ABI issues from direct externs.
/// - Does not filter devices using `MTDeviceIsAlive` before `MTDeviceStart` (returns false pre-start).
/// - Validates the canonical 96-byte `MTTouch` layout at runtime before forwarding coordinates.
/// - Stops cleanly before system sleep and restarts after a short delay on wake.
public final class MultitouchEngine {
    public typealias FrameHandler = (TouchFrame) -> Void

    private static let frameworkPath =
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"

    private typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias MTDeviceStartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
    private typealias MTDeviceStopFn = @convention(c) (UnsafeMutableRawPointer) -> Void
    private typealias MTDeviceIsBuiltInFn = @convention(c) (UnsafeMutableRawPointer) -> Bool
    private typealias MTContactCallbackFn = @convention(c) (
        UnsafeMutableRawPointer,
        UnsafeMutableRawPointer?,
        Int32,
        Double,
        Int32
    ) -> Int32
    private typealias MTContactCallbackWithRefconFn = @convention(c) (
        UnsafeMutableRawPointer,
        UnsafeMutableRawPointer?,
        Int32,
        Double,
        Int32,
        UnsafeMutableRawPointer?
    ) -> Int32
    private typealias MTRegisterCallbackFn = @convention(c) (
        UnsafeMutableRawPointer,
        MTContactCallbackFn
    ) -> Void
    private typealias MTRegisterCallbackWithRefconFn = @convention(c) (
        UnsafeMutableRawPointer,
        MTContactCallbackWithRefconFn,
        UnsafeMutableRawPointer?
    ) -> Void
    private typealias MTUnregisterCallbackFn = @convention(c) (
        UnsafeMutableRawPointer,
        UnsafeMutableRawPointer
    ) -> Void

    private struct TouchLayout {
        var stride: Int = 96
        var timestampOffset: Int = 8
        var idOffset: Int = 16
        var stateOffset: Int = 20
        var posXOffset: Int = 32
        var posYOffset: Int = 36
        var sizeOffset: Int = 48
    }

    private let lock = NSLock()
    private var handle: UnsafeMutableRawPointer?
    private var fnCreateList: MTDeviceCreateListFn?
    private var fnStart: MTDeviceStartFn?
    private var fnStop: MTDeviceStopFn?
    private var fnIsBuiltIn: MTDeviceIsBuiltInFn?
    private var fnRegister: MTRegisterCallbackFn?
    private var fnRegisterWithRefcon: MTRegisterCallbackWithRefconFn?
    private var fnUnregister: MTUnregisterCallbackFn?

    private var activeDevices: [UnsafeMutableRawPointer] = []
    private var totalDeviceCount: Int = 0
    private var isRunning = false
    private var usedRefconCallback = false
    private var layout = TouchLayout()
    private var layoutStatus: TouchLayoutStatus = .unknown
    private var multiContactValidFrames = 0
    private var consecutiveInvalidFrames = 0
    private var framesProcessed: UInt64 = 0
    private var lastError: String?

    private var frameHandler: FrameHandler?
    private var sleepObservers: [NSObjectProtocol] = []
    private var pendingRestartWorkItem: DispatchWorkItem?

    /// Fallback global pointer used only if `MTRegisterContactFrameCallbackWithRefcon` is absent.
    private static weak var sharedLegacyInstance: MultitouchEngine?

    public init() {
        loadFramework()
        registerPowerObservers()
    }

    deinit {
        stop()
        removePowerObservers()
        if let handle {
            dlclose(handle)
        }
    }

    public func setFrameHandler(_ handler: @escaping FrameHandler) {
        lock.lock()
        frameHandler = handler
        lock.unlock()
    }

    public var diagnostics: TrackpadDiagnostics {
        lock.lock()
        defer { lock.unlock() }
        return TrackpadDiagnostics(
            frameworkLoaded: handle != nil && fnCreateList != nil && fnStart != nil,
            deviceCount: totalDeviceCount,
            builtInDeviceCount: activeDevices.count,
            isRunning: isRunning,
            layoutStatus: layoutStatus,
            framesProcessed: framesProcessed,
            lastError: lastError
        )
    }

    @discardableResult
    public func start() -> Bool {
        lock.lock()
        guard !isRunning else {
            lock.unlock()
            return true
        }
        guard let fnCreateList, let fnStart else {
            lastError = "MultitouchSupport symbols unavailable."
            lock.unlock()
            return false
        }
        guard fnRegisterWithRefcon != nil || fnRegister != nil else {
            lastError = "No contact frame registration symbol available."
            lock.unlock()
            return false
        }

        guard let rawList = fnCreateList()?.takeRetainedValue() else {
            totalDeviceCount = 0
            lastError = "No multitouch devices found."
            lock.unlock()
            return false
        }

        let count = CFArrayGetCount(rawList)
        totalDeviceCount = count
        var candidates: [UnsafeMutableRawPointer] = []

        for index in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(rawList, index) else { continue }
            let mutablePtr = UnsafeMutableRawPointer(mutating: ptr)
            if let fnIsBuiltIn {
                if fnIsBuiltIn(mutablePtr) {
                    candidates.append(mutablePtr)
                }
            } else {
                candidates.append(mutablePtr)
            }
        }

        // Fall back to all detected devices only if no built-in device matched (e.g., Magic Trackpad).
        if candidates.isEmpty {
            for index in 0..<count {
                guard let ptr = CFArrayGetValueAtIndex(rawList, index) else { continue }
                candidates.append(UnsafeMutableRawPointer(mutating: ptr))
            }
        }

        guard !candidates.isEmpty else {
            lastError = "No usable trackpad devices available."
            lock.unlock()
            return false
        }

        // Keep device refs retained for the lifetime of active streaming.
        for device in candidates {
            _ = Unmanaged<AnyObject>.fromOpaque(device).retain()
        }

        activeDevices = candidates
        layoutStatus = .assumed
        multiContactValidFrames = 0
        consecutiveInvalidFrames = 0
        lastError = nil

        if let fnRegisterWithRefcon {
            usedRefconCallback = true
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            for device in candidates {
                fnRegisterWithRefcon(device, Self.refconCallback, refcon)
                _ = fnStart(device, 0)
            }
        } else if let fnRegister {
            usedRefconCallback = false
            Self.sharedLegacyInstance = self
            for device in candidates {
                fnRegister(device, Self.legacyCallback)
                _ = fnStart(device, 0)
            }
        }

        isRunning = true
        lock.unlock()
        return true
    }

    public func stop() {
        pendingRestartWorkItem?.cancel()
        pendingRestartWorkItem = nil

        lock.lock()
        guard isRunning else {
            lock.unlock()
            return
        }
        let devices = activeDevices
        activeDevices = []
        isRunning = false
        let fnStop = self.fnStop
        let fnUnregister = self.fnUnregister
        let wasRefcon = usedRefconCallback
        lock.unlock()

        for device in devices {
            if let fnUnregister {
                if wasRefcon {
                    let cbPtr = unsafeBitCast(Self.refconCallback, to: UnsafeMutableRawPointer.self)
                    fnUnregister(device, cbPtr)
                } else {
                    let cbPtr = unsafeBitCast(Self.legacyCallback, to: UnsafeMutableRawPointer.self)
                    fnUnregister(device, cbPtr)
                }
            }
            fnStop?(device)
            Unmanaged<AnyObject>.fromOpaque(device).release()
        }

        if !wasRefcon {
            Self.sharedLegacyInstance = nil
        }
    }

    private func loadFramework() {
        guard let lib = dlopen(Self.frameworkPath, RTLD_NOW) else {
            lastError = "Failed to load MultitouchSupport.framework."
            return
        }
        handle = lib

        func resolve<T>(_ name: String, as type: T.Type) -> T? {
            guard let symbol = dlsym(lib, name) else { return nil }
            return unsafeBitCast(symbol, to: type)
        }

        fnCreateList = resolve("MTDeviceCreateList", as: MTDeviceCreateListFn.self)
        fnStart = resolve("MTDeviceStart", as: MTDeviceStartFn.self)
        fnStop = resolve("MTDeviceStop", as: MTDeviceStopFn.self)
        fnIsBuiltIn = resolve("MTDeviceIsBuiltIn", as: MTDeviceIsBuiltInFn.self)
        fnRegister = resolve("MTRegisterContactFrameCallback", as: MTRegisterCallbackFn.self)
        fnRegisterWithRefcon = resolve(
            "MTRegisterContactFrameCallbackWithRefcon",
            as: MTRegisterCallbackWithRefconFn.self
        )
        fnUnregister = resolve("MTUnregisterContactFrameCallback", as: MTUnregisterCallbackFn.self)
    }

    private func registerPowerObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let willSleep = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.stop()
        }

        let didWake = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.pendingRestartWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                _ = self?.start()
            }
            self.pendingRestartWorkItem = work
            // Allow hardware & HID drivers to settle after wake before restarting MultitouchSupport.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
        }

        sleepObservers = [willSleep, didWake]
    }

    private func removePowerObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in sleepObservers {
            center.removeObserver(observer)
        }
        sleepObservers.removeAll()
    }

    private func handleRawFrame(
        device: UnsafeMutableRawPointer,
        data: UnsafeMutableRawPointer?,
        count: Int32,
        timestamp: Double
    ) {
        let touchCount = max(Int(count), 0)
        var parsedTouches: [TouchSample] = []
        parsedTouches.reserveCapacity(touchCount)

        lock.lock()
        let activeLayout = layout
        var frameValid = true

        if touchCount > 0, let basePtr = data {
            for index in 0..<touchCount {
                let ptr = basePtr.advanced(by: index * activeLayout.stride)
                let touchTimestamp = ptr.loadUnaligned(fromByteOffset: activeLayout.timestampOffset, as: Double.self)
                let rawID = ptr.loadUnaligned(fromByteOffset: activeLayout.idOffset, as: Int32.self)
                let rawState = ptr.loadUnaligned(fromByteOffset: activeLayout.stateOffset, as: Int32.self)
                let rawX = ptr.loadUnaligned(fromByteOffset: activeLayout.posXOffset, as: Float.self)
                let rawY = ptr.loadUnaligned(fromByteOffset: activeLayout.posYOffset, as: Float.self)
                let rawSize = ptr.loadUnaligned(fromByteOffset: activeLayout.sizeOffset, as: Float.self)

                let validState = (0...8).contains(rawState)
                let validID = (0...256).contains(rawID)
                let validX = rawX.isFinite && rawX >= -0.2 && rawX <= 1.2
                let validY = rawY.isFinite && rawY >= -0.2 && rawY <= 1.2
                let validSize = rawSize.isFinite && rawSize >= 0.0 && rawSize <= 50.0
                let validTime = !touchTimestamp.isNaN && touchTimestamp.isFinite

                if !(validState && validID && validX && validY && validSize && validTime) {
                    frameValid = false
                    break
                }

                parsedTouches.append(
                    TouchSample(
                        id: Int(rawID),
                        x: Double(rawX),
                        y: Double(rawY),
                        phase: TouchPhase(rawState: Int(rawState)),
                        size: Double(rawSize),
                        timestamp: touchTimestamp
                    )
                )
            }
        }

        if touchCount > 0 {
            if frameValid {
                consecutiveInvalidFrames = 0
                if touchCount >= 2 && layoutStatus == .assumed {
                    multiContactValidFrames += 1
                    if multiContactValidFrames >= 3 {
                        layoutStatus = .validated
                    }
                }
            } else {
                consecutiveInvalidFrames += 1
                if consecutiveInvalidFrames >= 10 {
                    layoutStatus = .failed
                    lastError = "MTTouch byte layout validation failed on this macOS version."
                }
                lock.unlock()
                return
            }
        }

        framesProcessed &+= 1
        let handler = frameHandler
        lock.unlock()

        let deviceID = UInt64(bitPattern: Int64(Int(bitPattern: device)))
        let frame = TouchFrame(deviceID: deviceID, timestamp: timestamp, touches: parsedTouches)
        handler?(frame)
    }

    private static let refconCallback: MTContactCallbackWithRefconFn = { device, data, count, timestamp, _, refcon in
        guard let refcon else { return 0 }
        let engine = Unmanaged<MultitouchEngine>.fromOpaque(refcon).takeUnretainedValue()
        engine.handleRawFrame(device: device, data: data, count: count, timestamp: timestamp)
        return 0
    }

    private static let legacyCallback: MTContactCallbackFn = { device, data, count, timestamp, _ in
        MultitouchEngine.sharedLegacyInstance?.handleRawFrame(
            device: device,
            data: data,
            count: count,
            timestamp: timestamp
        )
        return 0
    }
}
