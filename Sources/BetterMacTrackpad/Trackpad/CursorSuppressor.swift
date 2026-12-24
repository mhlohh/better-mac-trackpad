import ApplicationServices
import CoreGraphics
import Foundation

/// Suppresses pointer movement and scroll events via an active `CGEventTap`
/// strictly while a trackpad edge slide gesture is active.
///
/// Runs on a dedicated background thread with its own `CFRunLoop` so it never blocks
/// UI events or clicks inside the app's own menu bar popover.
public final class CursorSuppressor {
    public typealias SuppressionPredicate = @Sendable () -> Bool

    private let shouldSuppress: SuppressionPredicate
    private let lock = NSLock()
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var eventTap: CFMachPort?
    private var isRunning = false
    private var isEnabled = true

    public init(shouldSuppress: @escaping SuppressionPredicate) {
        self.shouldSuppress = shouldSuppress
    }

    deinit {
        stop()
    }

    /// Returns whether Accessibility permission is currently granted to this process.
    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            let options = [key: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    public var isTapActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return eventTap != nil && isRunning
    }

    public func setEnabled(_ enabled: Bool) {
        lock.lock()
        isEnabled = enabled
        lock.unlock()
        if !enabled {
            setCursorFrozen(false)
        }
    }

    /// Directly disassociates/re-associates hardware trackpad delta from cursor position.
    /// Works even before Accessibility is granted and prevents deadzone cursor drift.
    public func setCursorFrozen(_ frozen: Bool) {
        CGAssociateMouseAndMouseCursorPosition(boolean_t(frozen ? 0 : 1))
    }

    @discardableResult
    public func start() -> Bool {
        guard Self.isAccessibilityTrusted(prompt: false) else {
            return false
        }

        lock.lock()
        if isRunning {
            lock.unlock()
            return true
        }
        isRunning = true
        lock.unlock()

        let semaphore = DispatchSemaphore(value: 0)
        var succeeded = false

        let worker = Thread { [weak self] in
            guard let self else {
                semaphore.signal()
                return
            }

            let eventsOfInterest: [CGEventType] = [
                .mouseMoved,
                .leftMouseDragged,
                .rightMouseDragged,
                .otherMouseDragged,
                .scrollWheel
            ]
            let mask = eventsOfInterest.reduce(CGEventMask(0)) { partial, type in
                partial | (CGEventMask(1) << type.rawValue)
            }

            let refcon = Unmanaged.passUnretained(self).toOpaque()
            guard let tap = CGEvent.tapCreate(
                tap: .cghidEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: Self.eventTapCallback,
                userInfo: refcon
            ) else {
                self.lock.lock()
                self.isRunning = false
                self.lock.unlock()
                semaphore.signal()
                return
            }

            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0),
                  let loop = CFRunLoopGetCurrent() else {
                CFMachPortInvalidate(tap)
                self.lock.lock()
                self.isRunning = false
                self.lock.unlock()
                semaphore.signal()
                return
            }

            self.lock.lock()
            self.eventTap = tap
            self.runLoop = loop
            self.lock.unlock()

            CFRunLoopAddSource(loop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            succeeded = true
            semaphore.signal()

            CFRunLoopRun()

            CFRunLoopRemoveSource(loop, source, .commonModes)
            CFMachPortInvalidate(tap)

            self.lock.lock()
            self.eventTap = nil
            self.runLoop = nil
            self.isRunning = false
            self.lock.unlock()
        }
        worker.name = "com.mhlohh.BetterMacTrackpad.CursorSuppressor"
        worker.qualityOfService = .userInteractive

        lock.lock()
        thread = worker
        lock.unlock()

        worker.start()
        _ = semaphore.wait(timeout: .now() + 1.0)
        return succeeded
    }

    public func stop() {
        setCursorFrozen(false)

        lock.lock()
        let loop = runLoop
        isRunning = false
        thread = nil
        lock.unlock()

        if let loop {
            CFRunLoopStop(loop)
        }
    }

    private func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let tap = eventTap
            lock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        let enabled = isEnabled
        lock.unlock()

        if enabled && shouldSuppress() {
            return nil
        }

        return Unmanaged.passUnretained(event)
    }

    private static let eventTapCallback: CGEventTapCallBack = { proxy, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let suppressor = Unmanaged<CursorSuppressor>.fromOpaque(userInfo).takeUnretainedValue()
        return suppressor.handleEvent(proxy: proxy, type: type, event: event)
    }
}
