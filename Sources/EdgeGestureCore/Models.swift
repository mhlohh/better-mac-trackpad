import Foundation

/// Active trackpad edge zone mapped to a system control.
public enum EdgeZone: String, Codable, Equatable, Sendable {
    case none
    case left
    case right

    public var isEdge: Bool {
        self != .none
    }
}

/// Normalized touch lifecycle phase reported by MultitouchSupport.
public enum TouchPhase: Int, Codable, Equatable, Sendable {
    case notTracking = 0
    case startInRange = 1
    case hoverInRange = 2
    case makeTouch = 3
    case touching = 4
    case breakTouch = 5
    case lingerInRange = 6
    case outOfRange = 7
    case unknown = -1

    /// True only while a finger is physically making contact with the trackpad surface.
    public var isActiveContact: Bool {
        self == .makeTouch || self == .touching
    }

    public init(rawState: Int) {
        self = TouchPhase(rawValue: rawState) ?? .unknown
    }
}

/// A single contact sample normalized to `[0, 1]` on both axes.
/// Origin `(0, 0)` is bottom-left; `(1, 1)` is top-right.
public struct TouchSample: Equatable, Sendable {
    public let id: Int
    public let x: Double
    public let y: Double
    public let phase: TouchPhase
    public let size: Double
    public let timestamp: Double

    public init(
        id: Int,
        x: Double,
        y: Double,
        phase: TouchPhase,
        size: Double = 1.0,
        timestamp: Double = 0.0
    ) {
        self.id = id
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
        self.phase = phase
        self.size = size
        self.timestamp = timestamp
    }
}

/// A full snapshot frame of contacts from one trackpad device.
public struct TouchFrame: Equatable, Sendable {
    public let deviceID: UInt64
    public let timestamp: Double
    public let touches: [TouchSample]

    public init(deviceID: UInt64, timestamp: Double, touches: [TouchSample]) {
        self.deviceID = deviceID
        self.timestamp = timestamp
        self.touches = touches
    }
}

/// User-configurable preferences for edge sliders.
public struct EdgeSettings: Codable, Equatable, Sendable {
    public static let defaultEdgeWidthRatio = 0.12
    public static let minEdgeWidthRatio = 0.05
    public static let maxEdgeWidthRatio = 0.25

    public static let defaultSensitivity = 1.2
    public static let minSensitivity = 0.3
    public static let maxSensitivity = 3.0

    public var isEnabled: Bool
    public var edgeWidthRatio: Double
    public var volumeSensitivity: Double
    public var brightnessSensitivity: Double
    public var invertVolume: Bool
    public var invertBrightness: Bool
    public var suppressCursor: Bool
    public var hudEnabled: Bool
    public var hapticsEnabled: Bool
    public var topRightCornerMuteEnabled: Bool
    public var activationDeadzone: Double
    public var verticalDominanceRatio: Double
    public var maxLateralDriftRatio: Double
    public var maxSingleTouchSize: Double

    public init(
        isEnabled: Bool = true,
        edgeWidthRatio: Double = EdgeSettings.defaultEdgeWidthRatio,
        volumeSensitivity: Double = EdgeSettings.defaultSensitivity,
        brightnessSensitivity: Double = EdgeSettings.defaultSensitivity,
        invertVolume: Bool = false,
        invertBrightness: Bool = false,
        suppressCursor: Bool = true,
        hudEnabled: Bool = true,
        hapticsEnabled: Bool = true,
        topRightCornerMuteEnabled: Bool = true,
        activationDeadzone: Double = 0.018,
        verticalDominanceRatio: Double = 1.35,
        maxLateralDriftRatio: Double = 0.08,
        maxSingleTouchSize: Double = 2.8
    ) {
        self.isEnabled = isEnabled
        self.edgeWidthRatio = Self.clamp(edgeWidthRatio, min: Self.minEdgeWidthRatio, max: Self.maxEdgeWidthRatio)
        self.volumeSensitivity = Self.clamp(volumeSensitivity, min: Self.minSensitivity, max: Self.maxSensitivity)
        self.brightnessSensitivity = Self.clamp(brightnessSensitivity, min: Self.minSensitivity, max: Self.maxSensitivity)
        self.invertVolume = invertVolume
        self.invertBrightness = invertBrightness
        self.suppressCursor = suppressCursor
        self.hudEnabled = hudEnabled
        self.hapticsEnabled = hapticsEnabled
        self.topRightCornerMuteEnabled = topRightCornerMuteEnabled
        self.activationDeadzone = Self.clamp(activationDeadzone, min: 0.005, max: 0.08)
        self.verticalDominanceRatio = Self.clamp(verticalDominanceRatio, min: 1.0, max: 4.0)
        self.maxLateralDriftRatio = Self.clamp(maxLateralDriftRatio, min: 0.03, max: 0.25)
        self.maxSingleTouchSize = Self.clamp(maxSingleTouchSize, min: 0.8, max: 10.0)
    }

    public mutating func normalize() {
        self = EdgeSettings(
            isEnabled: isEnabled,
            edgeWidthRatio: edgeWidthRatio,
            volumeSensitivity: volumeSensitivity,
            brightnessSensitivity: brightnessSensitivity,
            invertVolume: invertVolume,
            invertBrightness: invertBrightness,
            suppressCursor: suppressCursor,
            hudEnabled: hudEnabled,
            hapticsEnabled: hapticsEnabled,
            topRightCornerMuteEnabled: topRightCornerMuteEnabled,
            activationDeadzone: activationDeadzone,
            verticalDominanceRatio: verticalDominanceRatio,
            maxLateralDriftRatio: maxLateralDriftRatio,
            maxSingleTouchSize: maxSingleTouchSize
        )
    }

    public static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        Swift.min(Swift.max(value, lower), upper)
    }
}

/// Current state of the single-finger edge gesture recognizer.
public enum GestureState: Equatable, Sendable {
    case idle
    case armed(EdgeZone)
    case sliding(EdgeZone)
    case cancelled

    public var isSliding: Bool {
        if case .sliding = self {
            return true
        }
        return false
    }

    public var activeZone: EdgeZone {
        switch self {
        case .armed(let zone), .sliding(let zone):
            return zone
        case .idle, .cancelled:
            return .none
        }
    }
}

/// Events emitted by `EdgeGestureEngine` in response to processed touch frames.
public enum EdgeGestureEvent: Equatable, Sendable {
    case stateChanged(GestureState)
    case began(zone: EdgeZone)
    case changed(zone: EdgeZone, delta: Double, rawDeltaY: Double)
    case ended(zone: EdgeZone)
    case cancelled(previousZone: EdgeZone)
    case topRightDoubleTapped
}

/// Haptic cue emitted when crossing discrete slider ticks or reaching an endpoint.
public enum HapticCue: Equatable, Sendable {
    case step
    case bound
}
