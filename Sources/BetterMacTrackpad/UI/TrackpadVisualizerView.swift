import EdgeGestureCore
import SwiftUI

/// Live proportional preview of the MacBook trackpad surface showing the active edge zones
/// and real-time single/multi-finger contact dots.
struct TrackpadVisualizerView: View {
    let edgeWidthRatio: Double
    let isEnabled: Bool
    let activeTouches: [TouchSample]
    let gestureState: EdgeGestureCore.GestureState
    let brightnessLevel: Double
    let volumeLevel: Double

    var body: some View {
        ZStack {
            GeometryReader { proxy in
                let size = proxy.size
                let stripWidth = max(size.width * edgeWidthRatio, 10)
                let isLeftActive = gestureState.activeZone == .left
                let isRightActive = gestureState.activeZone == .right

                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(isEnabled ? 0.06 : 0.03))

                    HStack(spacing: 0) {
                        // Left edge strip — Brightness
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 1.0, green: 0.78, blue: 0.25)
                                            .opacity(isEnabled ? (isLeftActive ? 0.42 : 0.20) : 0.06),
                                        Color.clear
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: stripWidth)

                        Spacer()

                        // Right edge strip — Volume
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.clear,
                                        Color(red: 0.32, green: 0.72, blue: 1.0)
                                            .opacity(isEnabled ? (isRightActive ? 0.42 : 0.20) : 0.06)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: stripWidth)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    // Subtle zone labels & live percentages
                    HStack {
                        VStack(spacing: 3) {
                            Image(systemName: "sun.max.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.25).opacity(isEnabled ? 0.95 : 0.4))
                            Text("\(Int((brightnessLevel * 100).rounded()))%")
                                .font(.system(size: 9, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, 8)

                        Spacer()

                        VStack(spacing: 2) {
                            Text(statusCaption)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        VStack(spacing: 3) {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(red: 0.32, green: 0.72, blue: 1.0).opacity(isEnabled ? 0.95 : 0.4))
                            Text("\(Int((volumeLevel * 100).rounded()))%")
                                .font(.system(size: 9, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.trailing, 8)
                    }

                    // Live touch contact dots (normalized y=0 bottom, y=1 top)
                    ForEach(activeTouches, id: \.id) { touch in
                        let px = touch.x * size.width
                        let py = (1.0 - touch.y) * size.height
                        let dotColor = color(for: touch)
                        Circle()
                            .fill(dotColor.opacity(0.9))
                            .frame(width: 14, height: 14)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5)
                            )
                            .shadow(color: dotColor.opacity(0.45), radius: 4)
                            .position(x: px, y: py)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                )
            }
        }
        .frame(height: 118)
        .accessibilityLabel("Live trackpad edge slider visualizer")
    }

    private var statusCaption: String {
        if !isEnabled {
            return "Paused"
        }
        switch gestureState {
        case .idle:
            return "Slide left or right edge"
        case .armed(.left):
            return "Brightness ready"
        case .armed(.right):
            return "Volume ready"
        case .sliding(.left):
            return "Adjusting brightness"
        case .sliding(.right):
            return "Adjusting volume"
        case .armed(.none), .sliding(.none), .cancelled:
            return "Normal tracking"
        }
    }

    private func color(for touch: TouchSample) -> Color {
        switch gestureState {
        case .sliding(.left):
            return Color(red: 1.0, green: 0.78, blue: 0.25)
        case .sliding(.right):
            return Color(red: 0.32, green: 0.72, blue: 1.0)
        case .armed:
            return .white
        case .sliding(.none), .idle, .cancelled:
            return .secondary
        }
    }
}
