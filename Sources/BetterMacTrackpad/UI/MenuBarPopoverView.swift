import EdgeGestureCore
import SwiftUI

private struct ClearGlassPopoverModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            content
                .background(.ultraThinMaterial)
        }
        #else
        content
            .background(.ultraThinMaterial)
        #endif
    }
}

struct MenuBarPopoverView: View {
    @ObservedObject var controller: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            TrackpadVisualizerView(
                edgeWidthRatio: controller.settings.edgeWidthRatio,
                isEnabled: controller.settings.isEnabled,
                activeTouches: controller.activeTouches,
                gestureState: controller.gestureState,
                brightnessLevel: controller.brightnessStatus.brightness,
                volumeLevel: controller.audioStatus.volume
            )

            slidersSection

            Divider()

            togglesSection

            if let notice = controller.noticeMessage {
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            footerSection
        }
        .padding(14)
        .frame(width: 316)
        .modifier(ClearGlassPopoverModifier())
        .onAppear {
            controller.setPopoverVisible(true)
            controller.refreshStatuses()
        }
        .onDisappear {
            controller.setPopoverVisible(false)
        }
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            if let iconImage = Self.loadAppLogo() {
                Image(nsImage: iconImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 28, height: 22)
            } else {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text("BetterMacTrackpad")
                        .font(.system(size: 13, weight: .semibold))
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 6, height: 6)
                }
                Text(headerSubtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle(
                "Enable edge sliders",
                isOn: Binding(
                    get: { controller.settings.isEnabled },
                    set: { value in controller.updateSettings { $0.isEnabled = value } }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
    }

    private var slidersSection: some View {
        VStack(spacing: 8) {
            sliderRow(
                title: "Edge width",
                valueText: "\(Int((controller.settings.edgeWidthRatio * 100).rounded()))%",
                value: Binding(
                    get: { controller.settings.edgeWidthRatio },
                    set: { value in controller.updateSettings { $0.edgeWidthRatio = value } }
                ),
                range: EdgeSettings.minEdgeWidthRatio...EdgeSettings.maxEdgeWidthRatio
            )

            sliderRow(
                title: "Volume speed",
                valueText: String(format: "%.1f×", controller.settings.volumeSensitivity),
                value: Binding(
                    get: { controller.settings.volumeSensitivity },
                    set: { value in controller.updateSettings { $0.volumeSensitivity = value } }
                ),
                range: EdgeSettings.minSensitivity...EdgeSettings.maxSensitivity
            )

            sliderRow(
                title: "Brightness speed",
                valueText: String(format: "%.1f×", controller.settings.brightnessSensitivity),
                value: Binding(
                    get: { controller.settings.brightnessSensitivity },
                    set: { value in controller.updateSettings { $0.brightnessSensitivity = value } }
                ),
                range: EdgeSettings.minSensitivity...EdgeSettings.maxSensitivity
            )
        }
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Text(valueText)
                    .font(.system(size: 11, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }

    private var togglesSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            compactToggle(
                "Freeze cursor while sliding",
                isOn: Binding(
                    get: { controller.settings.suppressCursor },
                    set: { value in controller.updateSettings { $0.suppressCursor = value } }
                )
            )

            if controller.settings.suppressCursor && !controller.accessibilityTrusted {
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text("Accessibility needed to freeze cursor.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Grant") {
                        controller.requestAccessibilityPermission()
                    }
                    .controlSize(.mini)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            compactToggle(
                "Double-tap top-right corner to mute",
                isOn: Binding(
                    get: { controller.settings.topRightCornerMuteEnabled },
                    set: { value in controller.updateSettings { $0.topRightCornerMuteEnabled = value } }
                )
            )

            HStack(spacing: 14) {
                compactToggle(
                    "Invert volume",
                    isOn: Binding(
                        get: { controller.settings.invertVolume },
                        set: { value in controller.updateSettings { $0.invertVolume = value } }
                    )
                )
                Spacer(minLength: 4)
                compactToggle(
                    "Invert brightness",
                    isOn: Binding(
                        get: { controller.settings.invertBrightness },
                        set: { value in controller.updateSettings { $0.invertBrightness = value } }
                    )
                )
            }

            HStack(spacing: 14) {
                compactToggle(
                    "HUD",
                    isOn: Binding(
                        get: { controller.settings.hudEnabled },
                        set: { value in controller.updateSettings { $0.hudEnabled = value } }
                    )
                )
                compactToggle(
                    "Haptics",
                    isOn: Binding(
                        get: { controller.settings.hapticsEnabled },
                        set: { value in controller.updateSettings { $0.hapticsEnabled = value } }
                    )
                )
                Spacer(minLength: 4)
                compactToggle(
                    "Launch at login",
                    isOn: Binding(
                        get: { controller.launchAtLogin },
                        set: { value in controller.setLaunchAtLogin(value) }
                    )
                )
            }
        }
    }

    private func compactToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .font(.system(size: 11))
            .toggleStyle(.checkbox)
            .controlSize(.small)
    }

    private var footerSection: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(trackpadFooterText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(capabilitiesFooterText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button("Quit") {
                controller.quit()
            }
            .controlSize(.small)
            .keyboardShortcut("q")
        }
    }

    private var statusDotColor: Color {
        if !controller.settings.isEnabled {
            return .secondary
        }
        return controller.trackpadDiagnostics.isRunning ? .green : .orange
    }

    private var headerSubtitle: String {
        if !controller.settings.isEnabled {
            return "Edge gestures paused"
        }
        if !controller.trackpadDiagnostics.isRunning {
            return controller.trackpadDiagnostics.lastError ?? "Waiting for built-in trackpad"
        }
        if controller.settings.suppressCursor && !controller.accessibilityTrusted {
            return "Active (cursor freeze needs Access)"
        }
        return "Left: Brightness · Right: Volume"
    }

    private var trackpadFooterText: String {
        let diag = controller.trackpadDiagnostics
        return "Trackpad: \(diag.builtInDeviceCount) active · Layout: \(diag.layoutStatus.rawValue)"
    }

    private var capabilitiesFooterText: String {
        let bri = controller.brightnessStatus.isAvailable ? "Built-in OK" : (controller.brightnessStatus.reason ?? "N/A")
        let vol = controller.audioStatus.isControllable ? controller.audioStatus.name : "\(controller.audioStatus.name) (fixed)"
        return "Display: \(bri) · Audio: \(vol)"
    }

    private static func loadAppLogo() -> NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return NSApp.applicationIconImage
    }
}
