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
    private var volumeAccumulator: Double = 0
    private var brightnessAccumulator: Double = 0
    private var refreshTimer: Timer?
    private var isStarted = false

    private static let quarterStep: Double = 1.0 / 64.0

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
            guard let engine else { return }
            let events = engine.process(frame: frame)
            let active = frame.touches.filter { $0.phase.isActiveContact }

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.activeTouches = active
                self.handleGestureEvents(events)
            }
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

        // Periodically refresh Accessibility & diagnostics while running (lightweight 2s poll).
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshStatuses()
            }
        }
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

        for event in events {
            switch event {
            case .stateChanged(let newState):
                gestureState = newState
                if settings.suppressCursor && settings.isEnabled {
                    cursorSuppressor.setCursorFrozen(newState.activeZone.isEdge)
                } else {
                    cursorSuppressor.setCursorFrozen(false)
                }

            case .began(let zone):
                switch zone {
                case .right:
                    volumeAccumulator = 0
                    audioStatus = volumeController.status()
                    volumeDetents.reset(initialValue: audioStatus.volume)
                case .left:
                    brightnessAccumulator = 0
                    brightnessStatus = brightnessController.status()
                    brightnessDetents.reset(initialValue: brightnessStatus.brightness)
                case .none:
                    break
                }

            case .changed(let zone, let delta, _):
                switch zone {
                case .right:
                    handleVolumeDelta(delta)
                case .left:
                    handleBrightnessDelta(delta)
                case .none:
                    break
                }

            case .ended, .cancelled:
                volumeAccumulator = 0
                brightnessAccumulator = 0
                cursorSuppressor.setCursorFrozen(false)
            }
        }
    }

    private func handleVolumeDelta(_ delta: Double) {
        // Native macOS media key quarter-steps (triggers real macOS volume & MacBook's native HUD).
        if accessibilityTrusted {
            volumeAccumulator += delta
            let steps = Int((volumeAccumulator / Self.quarterStep).rounded(.towardZero))
            if steps != 0 {
                volumeAccumulator -= Double(steps) * Self.quarterStep
                if nativeMediaKeys.adjustVolume(steps: steps) {
                    let current = volumeController.currentVolume() ?? audioStatus.volume
                    let muted = volumeController.isMuted()
                    audioStatus = AudioDeviceStatus(
                        name: audioStatus.name,
                        isControllable: true,
                        volume: current,
                        isMuted: muted
                    )
                    if let cue = volumeDetents.update(value: current) {
                        hapticsController.trigger(cue, enabled: settings.hapticsEnabled)
                    }
                    return
                }
            } else {
                return
            }
        }

        // Without Accessibility, still adjust volume directly (macOS native HUD requires Accessibility).
        if let updated = volumeController.adjust(by: delta) {
            let muted = volumeController.isMuted()
            audioStatus = AudioDeviceStatus(
                name: audioStatus.name,
                isControllable: true,
                volume: updated,
                isMuted: muted
            )
            if settings.hudEnabled && !accessibilityTrusted {
                noticeMessage = "Grant Accessibility to show the native macOS HUD."
            }
            if let cue = volumeDetents.update(value: updated) {
                hapticsController.trigger(cue, enabled: settings.hapticsEnabled)
            }
        } else {
            noticeMessage = "Current audio output (\(audioStatus.name)) doesn't support volume control."
        }
    }

    private func handleBrightnessDelta(_ delta: Double) {
        // Native macOS media key quarter-steps (triggers real macOS brightness & MacBook's native HUD).
        if accessibilityTrusted {
            brightnessAccumulator += delta
            let steps = Int((brightnessAccumulator / Self.quarterStep).rounded(.towardZero))
            if steps != 0 {
                brightnessAccumulator -= Double(steps) * Self.quarterStep
                if nativeMediaKeys.adjustBrightness(steps: steps) {
                    let current = brightnessController.currentBrightness() ?? brightnessStatus.brightness
                    brightnessStatus = DisplayBrightnessStatus(
                        isAvailable: true,
                        brightness: current,
                        reason: nil
                    )
                    if let cue = brightnessDetents.update(value: current) {
                        hapticsController.trigger(cue, enabled: settings.hapticsEnabled)
                    }
                    return
                }
            } else {
                return
            }
        }

        // Without Accessibility, still adjust brightness directly (macOS native HUD requires Accessibility).
        if let updated = brightnessController.adjust(by: delta) {
            brightnessStatus = DisplayBrightnessStatus(
                isAvailable: true,
                brightness: updated,
                reason: nil
            )
            if settings.hudEnabled && !accessibilityTrusted {
                noticeMessage = "Grant Accessibility to show the native macOS HUD."
            }
            if let cue = brightnessDetents.update(value: updated) {
                hapticsController.trigger(cue, enabled: settings.hapticsEnabled)
            }
        } else {
            noticeMessage = brightnessStatus.reason ?? "Built-in display brightness unavailable."
        }
    }
}
