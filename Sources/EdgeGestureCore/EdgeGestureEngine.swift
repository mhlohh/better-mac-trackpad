import Foundation

/// Pure, deterministic state machine that turns raw single-finger trackpad frames
/// into edge volume/brightness slider deltas.
///
/// Safety rules to avoid accidental triggers:
/// - Only one active finger may drive a slider.
/// - The finger must *start* inside the left or right edge strip.
/// - A vertical-dominance deadzone rejects horizontal swipes and micro-jitters.
/// - Excessive lateral drift or oversized palm touches cancel the gesture until all fingers lift.
public final class EdgeGestureEngine: @unchecked Sendable {
    private let lock = NSLock()

    private var _settings: EdgeSettings
    private var _state: GestureState = .idle
    private var activeTouchID: Int?
    private var anchorX: Double = 0
    private var anchorY: Double = 0
    private var lastY: Double = 0
    private var armedTimestamp: Double = 0
    private var lastTopRightTapTime: Double?
    private var lastTopRightTapX: Double = 0
    private var lastTopRightTapY: Double = 0

    private static let topRightCornerMinY: Double = 0.78
    private static let tapMaxDuration: Double = 0.28
    private static let doubleTapWindow: Double = 0.38
    private static let doubleTapMaxDistance: Double = 0.09

    public init(settings: EdgeSettings = EdgeSettings()) {
        var normalized = settings
        normalized.normalize()
        self._settings = normalized
    }

    public var settings: EdgeSettings {
        lock.lock()
        defer { lock.unlock() }
        return _settings
    }

    public var state: GestureState {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    /// Lock-protected fast check used by `CursorSuppressor`'s event tap callback.
    public var isSliding: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _state.isSliding
    }

    /// True while a finger is either armed in an edge zone or actively sliding.
    public var isEdgeActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _state.activeZone.isEdge
    }

    /// Updates settings. If disabled mid-gesture, emits termination events and resets to `.idle`.
    @discardableResult
    public func updateSettings(_ newSettings: EdgeSettings) -> [EdgeGestureEvent] {
        var normalized = newSettings
        normalized.normalize()

        lock.lock()
        defer { lock.unlock() }
        _settings = normalized

        guard !normalized.isEnabled else {
            return []
        }
        return resetLocked(emitTermination: true)
    }

    /// Resets the state machine (e.g., on sleep or device disconnect).
    @discardableResult
    public func reset() -> [EdgeGestureEvent] {
        lock.lock()
        defer { lock.unlock() }
        return resetLocked(emitTermination: true)
    }

    /// Classifies a normalized X coordinate (`0...1`) into left/right edge or center.
    public func classifyZone(x: Double) -> EdgeZone {
        lock.lock()
        let width = _settings.edgeWidthRatio
        lock.unlock()
        return Self.classifyZone(x: x, edgeWidthRatio: width)
    }

    public static func classifyZone(x: Double, edgeWidthRatio: Double) -> EdgeZone {
        if x <= edgeWidthRatio {
            return .left
        }
        if x >= (1.0 - edgeWidthRatio) {
            return .right
        }
        return .none
    }

    /// Processes a single trackpad frame and returns any resulting gesture events.
    public func process(frame: TouchFrame) -> [EdgeGestureEvent] {
        lock.lock()
        defer { lock.unlock() }

        guard _settings.isEnabled else {
            return resetLocked(emitTermination: true)
        }

        let active = frame.touches.filter { $0.phase.isActiveContact }
        var events: [EdgeGestureEvent] = []

        switch _state {
        case .idle:
            guard !active.isEmpty else {
                return []
            }
            guard active.count == 1, let contact = active.first else {
                // Multi-finger touch started; wait until all contacts lift.
                lastTopRightTapTime = nil
                transitionLocked(to: .cancelled, events: &events)
                return events
            }
            guard contact.size <= _settings.maxSingleTouchSize else {
                // Likely palm/side-hand contact.
                lastTopRightTapTime = nil
                transitionLocked(to: .cancelled, events: &events)
                return events
            }

            let zone = Self.classifyZone(x: contact.x, edgeWidthRatio: _settings.edgeWidthRatio)
            guard zone.isEdge else {
                // Touch began in the center; dragging into an edge must not trigger.
                lastTopRightTapTime = nil
                transitionLocked(to: .cancelled, events: &events)
                return events
            }

            activeTouchID = contact.id
            anchorX = contact.x
            anchorY = contact.y
            lastY = contact.y
            armedTimestamp = frame.timestamp
            transitionLocked(to: .armed(zone), events: &events)

        case .armed(let zone):
            if active.isEmpty {
                let tapX = anchorX
                let tapY = anchorY
                let tapDuration = frame.timestamp - armedTimestamp
                clearTrackingLocked()
                transitionLocked(to: .idle, events: &events)

                if zone == .right,
                   _settings.topRightCornerMuteEnabled,
                   tapY >= Self.topRightCornerMinY,
                   tapDuration >= 0 && tapDuration <= Self.tapMaxDuration {
                    if let prevTime = lastTopRightTapTime,
                       (frame.timestamp - prevTime) <= Self.doubleTapWindow,
                       hypot(tapX - lastTopRightTapX, tapY - lastTopRightTapY) <= Self.doubleTapMaxDistance {
                        lastTopRightTapTime = nil
                        events.append(.topRightDoubleTapped)
                    } else {
                        lastTopRightTapTime = frame.timestamp
                        lastTopRightTapX = tapX
                        lastTopRightTapY = tapY
                    }
                } else {
                    lastTopRightTapTime = nil
                }
                return events
            }

            guard active.count == 1,
                  let contact = active.first,
                  contact.id == activeTouchID,
                  contact.size <= _settings.maxSingleTouchSize else {
                clearTrackingLocked()
                events.append(.cancelled(previousZone: zone))
                transitionLocked(to: .cancelled, events: &events)
                return events
            }

            let dx = contact.x - anchorX
            let dy = contact.y - anchorY

            if abs(dx) > _settings.maxLateralDriftRatio {
                clearTrackingLocked()
                events.append(.cancelled(previousZone: zone))
                transitionLocked(to: .cancelled, events: &events)
                return events
            }

            let absDX = abs(dx)
            let absDY = abs(dy)
            if absDY >= _settings.activationDeadzone && absDY >= absDX * _settings.verticalDominanceRatio {
                lastY = contact.y
                transitionLocked(to: .sliding(zone), events: &events)
                events.append(.began(zone: zone))

                let delta = scaledDelta(rawDeltaY: dy, zone: zone, settings: _settings)
                if delta != 0 {
                    events.append(.changed(zone: zone, delta: delta, rawDeltaY: dy))
                }
            } else if absDX >= _settings.activationDeadzone && absDX > absDY {
                // Intentional horizontal swipe along the edge.
                clearTrackingLocked()
                events.append(.cancelled(previousZone: zone))
                transitionLocked(to: .cancelled, events: &events)
            }

        case .sliding(let zone):
            if active.isEmpty {
                clearTrackingLocked()
                events.append(.ended(zone: zone))
                transitionLocked(to: .idle, events: &events)
                return events
            }

            guard active.count == 1,
                  let contact = active.first,
                  contact.id == activeTouchID,
                  contact.size <= _settings.maxSingleTouchSize else {
                clearTrackingLocked()
                events.append(.cancelled(previousZone: zone))
                transitionLocked(to: .cancelled, events: &events)
                return events
            }

            if abs(contact.x - anchorX) > _settings.maxLateralDriftRatio {
                clearTrackingLocked()
                events.append(.cancelled(previousZone: zone))
                transitionLocked(to: .cancelled, events: &events)
                return events
            }

            let rawDeltaY = contact.y - lastY
            lastY = contact.y

            if abs(rawDeltaY) > 1e-6 {
                let delta = scaledDelta(rawDeltaY: rawDeltaY, zone: zone, settings: _settings)
                events.append(.changed(zone: zone, delta: delta, rawDeltaY: rawDeltaY))
            }

        case .cancelled:
            if active.isEmpty {
                clearTrackingLocked()
                transitionLocked(to: .idle, events: &events)
            }
        }

        return events
    }

    private func scaledDelta(rawDeltaY: Double, zone: EdgeZone, settings: EdgeSettings) -> Double {
        switch zone {
        case .right:
            let sign = settings.invertVolume ? -1.0 : 1.0
            return rawDeltaY * settings.volumeSensitivity * sign
        case .left:
            let sign = settings.invertBrightness ? -1.0 : 1.0
            return rawDeltaY * settings.brightnessSensitivity * sign
        case .none:
            return 0.0
        }
    }

    private func transitionLocked(to newState: GestureState, events: inout [EdgeGestureEvent]) {
        guard _state != newState else { return }
        _state = newState
        events.append(.stateChanged(newState))
    }

    private func clearTrackingLocked() {
        activeTouchID = nil
        anchorX = 0
        anchorY = 0
        lastY = 0
    }

    private func resetLocked(emitTermination: Bool) -> [EdgeGestureEvent] {
        var events: [EdgeGestureEvent] = []
        let previous = _state
        clearTrackingLocked()

        if emitTermination {
            switch previous {
            case .sliding(let zone):
                events.append(.ended(zone: zone))
            case .armed(let zone):
                events.append(.cancelled(previousZone: zone))
            case .idle, .cancelled:
                break
            }
        }

        if previous != .idle {
            transitionLocked(to: .idle, events: &events)
        }
        return events
    }
}

/// Maps continuous `0...1` levels to macOS-style 16-step haptic detents and min/max boundary cues.
public struct HapticDetentTracker: Sendable {
    public let stepCount: Int
    private var lastStep: Int?
    private var lastBoundHit: Int? // 0 for min, stepCount for max

    public init(stepCount: Int = 16) {
        self.stepCount = max(stepCount, 2)
    }

    public mutating func reset(initialValue: Double? = nil) {
        if let value = initialValue {
            let clamped = EdgeSettings.clamp(value, min: 0.0, max: 1.0)
            lastStep = Int((clamped * Double(stepCount)).rounded())
            if clamped <= 0.0001 {
                lastBoundHit = 0
            } else if clamped >= 0.9999 {
                lastBoundHit = stepCount
            } else {
                lastBoundHit = nil
            }
        } else {
            lastStep = nil
            lastBoundHit = nil
        }
    }

    /// Evaluates an updated level (`0...1`) and returns a haptic cue if a detent or endpoint was crossed.
    public mutating func update(value: Double) -> HapticCue? {
        let clamped = EdgeSettings.clamp(value, min: 0.0, max: 1.0)
        let bucket = Int((clamped * Double(stepCount)).rounded())

        if clamped <= 0.0001 {
            lastStep = 0
            if lastBoundHit != 0 {
                lastBoundHit = 0
                return .bound
            }
            return nil
        }

        if clamped >= 0.9999 {
            lastStep = stepCount
            if lastBoundHit != stepCount {
                lastBoundHit = stepCount
                return .bound
            }
            return nil
        }

        lastBoundHit = nil
        defer { lastStep = bucket }

        guard let previous = lastStep else {
            return nil
        }
        return bucket != previous ? .step : nil
    }
}
