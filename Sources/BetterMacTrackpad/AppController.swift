import AppKit
import Combine
import EdgeGestureCore
import Foundation

/// Main coordinator connecting `MultitouchEngine`, `EdgeGestureEngine`, `CursorSuppressor`,
/// native/direct volume & brightness controllers, Force Touch `MTActuator` haptics, HUD, and popover UI.
@MainActor
public final class AppController: ObservableObject {
    @Published public var settings: EdgeSettings
    @Published public private(set) var gestureState: GestureState = .idle
    @Published public private(set) var activeTouches: [TouchSample] = []
    @Published public private(set) var accessibilityTrusted: Bool = false
    @Published public private(set) var trackpadDiagnostics: TrackpadDiagnostics
    @Published public private(set) var audioStatus: AudioDeviceStatus
    @Published public private(set) var brightnessStatus: DisplayBrightnessStatus
    @Published public private(set) var launchAtLogin: Bool = false
    @Published public private(set) var noticeMessage: String?

    private let settingsStore = SettingsStore()
    private let gestureEngine: EdgeGestureEngine
    private let multitouchEngine = MultitouchEngine()
    private let cursorSuppressor: CursorSuppressor
    private let volumeController = VolumeController()
    private let brightnessController = BrightnessController()
    private let nativeMediaKeys = NativeMediaKeyController()
    private let hapticsController = HapticsController()
    private let hudController = HUDWindowController()
    private let launchAtLoginManager = LaunchAtLoginManager()

    private var volumeDetents = HapticDetentTracker(stepCount: 32)
    private var brightnessDetents = HapticDetentTracker(stepCount: 32)
    private var pendingVolumeDelta: Double = 0
    private var pendingBrightnessDelta: Double = 0
    private var lastVolumeWriteTime: TimeInterval = 0
    private var lastBrightnessWriteTime: TimeInterval = 0
    private var cachedSlideBrightness: Double?
    private var refreshTimer: Timer?
    private var isStarted = false
    private let uiGateLock = NSLock()
    private var _isPopoverVisible = false
    private var lastVisualizerUpdate: TimeInterval = 0

    public init() {
        let loaded = settingsStore.load()
        let engine = EdgeGestureEngine(settings: loaded)
        self.settings = loaded
        self.gestureEngine = engine
        self.cursorSuppressor = CursorSuppressor(shouldSuppress: { [weak engine] in
            engine?.isEdgeActive ?? false
        })
        self.trackpadDiagnostics = multitouchEngine.diagnostics
        self.audioStatus = volumeController.status()
        self.brightnessStatus = brightnessController.status()
        self.accessibilityTrusted = CursorSuppressor.isAccessibilityTrusted(prompt: false)
        self.launchAtLogin = launchAtLoginManager.isEnabled

        multitouchEngine.setFrameHandler { [weak self, weak engine] frame in
            guard let self, let engine else { return }
            let events = engine.process(frame: frame)

            let now = ProcessInfo.processInfo.systemUptime
            self.uiGateLock.lock()
            let popoverOpen = self._isPopoverVisible
            let shouldUpdateVisualizer = popoverOpen && ((now - self.lastVisualizerUpdate) >= 0.033)
            if shouldUpdateVisualizer {
                self.lastVisualizerUpdate = now
            }
            self.uiGateLock.unlock()

            // Avoid hopping to @MainActor at 125 Hz when there are no gesture events and the popover is closed.
            guard !events.isEmpty || shouldUpdateVisualizer else {
                return
            }

            let active = shouldUpdateVisualizer ? frame.touches.filter { $0.phase.isActiveContact } : []
            Task { @MainActor [weak self] in
                guard let self else { return }
                if shouldUpdateVisualizer {
                    self.activeTouches = active
                }
                if !events.isEmpty {
                    self.handleGestureEvents(events)
                }
            }
        }
    }

    public func setPopoverVisible(_ visible: Bool) {
        uiGateLock.lock()
        _isPopoverVisible = visible
        uiGateLock.unlock()
        if !visible && !activeTouches.isEmpty {
            activeTouches = []
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        cursorSuppressor.setEnabled(settings.isEnabled && settings.suppressCursor)
        _ = multitouchEngine.start()

        if !CursorSuppressor.isAccessibilityTrusted(prompt: false) {
            _ = CursorSuppressor.isAccessibilityTrusted(prompt: true)
        }
        if settings.suppressCursor {
            _ = cursorSuppressor.start()
        }

        refreshStatuses()

        // Refresh Accessibility & diagnostics only while popover is open or at a low 5s cadence.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isPopoverOpen() || !self.accessibilityTrusted {
                    self.refreshStatuses()
                }
            }
        }
    }

    private func isPopoverOpen() -> Bool {
        uiGateLock.lock()
        defer { uiGateLock.unlock() }
        return _isPopoverVisible
    }

    public func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        _ = gestureEngine.reset()
        cursorSuppressor.stop()
        multitouchEngine.stop()
        hudController.hideImmediately()
        isStarted = false
    }

    public func updateSettings(_ mutate: (inout EdgeSettings) -> Void) {
        var next = settings
        mutate(&next)
        next.normalize()
        settings = next
        settingsStore.save(next)

        let events = gestureEngine.updateSettings(next)
        handleGestureEvents(events)

        cursorSuppressor.setEnabled(next.isEnabled && next.suppressCursor)
        if next.suppressCursor && next.isEnabled && CursorSuppressor.isAccessibilityTrusted(prompt: false) {
            _ = cursorSuppressor.start()
        } else if !next.suppressCursor || !next.isEnabled {
            cursorSuppressor.stop()
        }

        refreshStatuses()
    }

    public func refreshStatuses() {
        let trusted = CursorSuppressor.isAccessibilityTrusted(prompt: false)
        accessibilityTrusted = trusted

        if trusted && settings.isEnabled && settings.suppressCursor && !cursorSuppressor.isTapActive {
            _ = cursorSuppressor.start()
        }

        trackpadDiagnostics = multitouchEngine.diagnostics
        audioStatus = volumeController.status()
        brightnessStatus = brightnessController.status()
        launchAtLogin = launchAtLoginManager.isEnabled
    }

    public func requestAccessibilityPermission() {
        _ = CursorSuppressor.isAccessibilityTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        noticeMessage = "Toggle BetterMacTrackpad on in Privacy & Security → Accessibility."
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        if let error = launchAtLoginManager.setEnabled(enabled) {
            noticeMessage = error
        } else {
            noticeMessage = nil
        }
        launchAtLogin = launchAtLoginManager.isEnabled
    }

    public func quit() {
        stop()
        NSApp.terminate(nil)
    }

    private func handleGestureEvents(_ events: [EdgeGestureEvent]) {
        guard !events.isEmpty else { return }

        uiGateLock.lock()
        let popoverOpen = _isPopoverVisible
        uiGateLock.unlock()

        for event in events {
            switch event {
            case .stateChanged(let newState):
                if popoverOpen {
                    gestureState = newState
                }
                if settings.suppressCursor && settings.isEnabled {
                    cursorSuppressor.setCursorFrozen(newState.activeZone.isEdge)
                } else {
                    cursorSuppressor.setCursorFrozen(false)
                }

            case .began(let zone):
                switch zone {
                case .right:
                    pendingVolumeDelta = 0
                    lastVolumeWriteTime = 0
                    let current = volumeController.currentVolume() ?? audioStatus.volume
                    volumeDetents.reset(initialValue: current)
                case .left:
                    pendingBrightnessDelta = 0
                    lastBrightnessWriteTime = 0
                    let current = brightnessController.currentBrightness() ?? brightnessStatus.brightness
                    cachedSlideBrightness = current
                    brightnessDetents.reset(initialValue: current)
                case .none:
                    break
                }

            case .changed(let zone, let delta, _):
                switch zone {
                case .right:
                    handleVolumeDelta(delta, popoverOpen: popoverOpen)
                case .left:
                    handleBrightnessDelta(delta, popoverOpen: popoverOpen)
                case .none:
                    break
                }

            case .ended, .cancelled:
                pendingVolumeDelta = 0
                pendingBrightnessDelta = 0
                cachedSlideBrightness = nil
                cursorSuppressor.setCursorFrozen(false)

            case .topRightDoubleTapped:
                if let result = volumeController.toggleMute() {
                    if isPopoverOpen() {
                        audioStatus = AudioDeviceStatus(
                            name: audioStatus.name,
                            isControllable: true,
                            volume: result.volume,
                            isMuted: result.isMuted
                        )
                    }
                    if settings.hudEnabled {
                        hudController.show(kind: .volume, level: result.volume, isMuted: result.isMuted)
                    }
                    hapticsController.trigger(.bound, enabled: settings.hapticsEnabled)
                }
            }
        }
    }

    private func handleVolumeDelta(_ delta: Double, popoverOpen: Bool) {
        pendingVolumeDelta += delta
        let now = ProcessInfo.processInfo.systemUptime
        guard abs(pendingVolumeDelta) >= 0.004 && (now - lastVolumeWriteTime) >= 0.016 else {
            return
        }
        let stepDelta = pendingVolumeDelta
        pendingVolumeDelta = 0
        lastVolumeWriteTime = now

        if let updated = volumeController.adjust(by: stepDelta) {
            let muted = volumeController.isMuted()
            if popoverOpen {
                audioStatus = AudioDeviceStatus(
                    name: audioStatus.name,
                    isControllable: true,
                    volume: updated,
                    isMuted: muted
                )
            }
            if settings.hudEnabled {
                hudController.show(kind: .volume, level: updated, isMuted: muted)
            }
            if let cue = volumeDetents.update(value: updated) {
                hapticsController.trigger(cue, enabled: settings.hapticsEnabled)
            }
        } else if popoverOpen {
            noticeMessage = "Current audio output (\(audioStatus.name)) doesn't support volume control."
        }
    }

    private func handleBrightnessDelta(_ delta: Double, popoverOpen: Bool) {
        pendingBrightnessDelta += delta
        let now = ProcessInfo.processInfo.systemUptime
        guard abs(pendingBrightnessDelta) >= 0.004 && (now - lastBrightnessWriteTime) >= 0.016 else {
            return
        }
        let stepDelta = pendingBrightnessDelta
        pendingBrightnessDelta = 0
        lastBrightnessWriteTime = now

        let base = cachedSlideBrightness ?? brightnessController.currentBrightness() ?? brightnessStatus.brightness
        let target = EdgeSettings.clamp(base + stepDelta, min: 0.0, max: 1.0)
        if let updated = brightnessController.setBrightnessFast(target) {
            cachedSlideBrightness = updated
            if popoverOpen {
                brightnessStatus = DisplayBrightnessStatus(
                    isAvailable: true,
                    brightness: updated,
                    reason: nil
                )
            }
            if settings.hudEnabled {
                hudController.show(kind: .brightness, level: updated)
            }
            if let cue = brightnessDetents.update(value: updated) {
                hapticsController.trigger(cue, enabled: settings.hapticsEnabled)
            }
        } else if popoverOpen {
            noticeMessage = brightnessStatus.reason ?? "Built-in display brightness unavailable."
        }
    }
}
