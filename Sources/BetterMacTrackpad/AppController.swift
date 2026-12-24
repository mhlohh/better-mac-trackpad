import AppKit
import Combine
import EdgeGestureCore
import Foundation

/// Main coordinator connecting `MultitouchEngine`, `EdgeGestureEngine`, `CursorSuppressor`,
/// system volume/brightness controllers, haptics, HUD, and the menu bar popover UI.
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
    private let hapticsController = HapticsController()
    private let hudController = HUDWindowController()
    private let launchAtLoginManager = LaunchAtLoginManager()

    private var volumeDetents = HapticDetentTracker(stepCount: 16)
    private var brightnessDetents = HapticDetentTracker(stepCount: 16)
    private var refreshTimer: Timer?
    private var isStarted = false

    public init() {
        let loaded = settingsStore.load()
        let engine = EdgeGestureEngine(settings: loaded)
        self.settings = loaded
        self.gestureEngine = engine
        self.cursorSuppressor = CursorSuppressor(shouldSuppress: { [weak engine] in
            engine?.isSliding ?? false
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

            case .began(let zone):
                switch zone {
                case .right:
                    audioStatus = volumeController.status()
                    volumeDetents.reset(initialValue: audioStatus.volume)
                case .left:
                    brightnessStatus = brightnessController.status()
                    brightnessDetents.reset(initialValue: brightnessStatus.brightness)
                case .none:
                    break
                }

            case .changed(let zone, let delta, _):
                switch zone {
                case .right:
                    if let updated = volumeController.adjust(by: delta) {
                        let muted = volumeController.isMuted()
                        audioStatus = AudioDeviceStatus(
                            name: audioStatus.name,
                            isControllable: true,
                            volume: updated,
                            isMuted: muted
                        )
                        if settings.hudEnabled {
                            hudController.show(kind: .volume, level: updated, isMuted: muted)
                        }
                        if let cue = volumeDetents.update(value: updated) {
                            hapticsController.trigger(cue, enabled: settings.hapticsEnabled)
                        }
                    } else if settings.hudEnabled {
                        noticeMessage = "Current audio output (\(audioStatus.name)) doesn't support volume control."
                    }

                case .left:
                    if let updated = brightnessController.adjust(by: delta) {
                        brightnessStatus = DisplayBrightnessStatus(
                            isAvailable: true,
                            brightness: updated,
                            reason: nil
                        )
                        if settings.hudEnabled {
                            hudController.show(kind: .brightness, level: updated)
                        }
                        if let cue = brightnessDetents.update(value: updated) {
                            hapticsController.trigger(cue, enabled: settings.hapticsEnabled)
                        }
                    } else {
                        noticeMessage = brightnessStatus.reason ?? "Built-in display brightness unavailable."
                    }

                case .none:
                    break
                }

            case .ended, .cancelled:
                break
            }
        }
    }
}
