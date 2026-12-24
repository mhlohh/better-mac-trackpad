import AppKit
import SwiftUI

public enum HUDKind: Equatable {
    case volume
    case brightness
}

@MainActor
private final class HUDViewModel: ObservableObject {
    @Published var kind: HUDKind = .volume
    @Published var level: Double = 0.5
    @Published var isMuted: Bool = false

    var symbolName: String {
        switch kind {
        case .brightness:
            return level < 0.35 ? "sun.min.fill" : "sun.max.fill"
        case .volume:
            if isMuted || level <= 0.001 {
                return "speaker.slash.fill"
            }
            if level < 0.33 {
                return "speaker.wave.1.fill"
            }
            if level < 0.66 {
                return "speaker.wave.2.fill"
            }
            return "speaker.wave.3.fill"
        }
    }

    var accentColor: Color {
        switch kind {
        case .brightness:
            return Color(red: 1.0, green: 0.78, blue: 0.25)
        case .volume:
            return Color(red: 0.32, green: 0.72, blue: 1.0)
        }
    }

    var title: String {
        switch kind {
        case .brightness:
            return "Brightness"
        case .volume:
            return "Volume"
        }
    }
}

private struct VisualEffectBlur: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

private struct HUDContentView: View {
    @ObservedObject var model: HUDViewModel
    private let segments = 16

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: model.symbolName)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(model.isMuted && model.kind == .volume ? .secondary : model.accentColor)
                .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(model.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((model.level * 100).rounded()))%")
                        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.primary)
                }

                HStack(spacing: 3) {
                    let filled = Int((model.level * Double(segments)).rounded())
                    ForEach(0..<segments, id: \.self) { index in
                        Capsule()
                            .fill(index < filled ? model.accentColor : Color.primary.opacity(0.16))
                            .frame(height: 6)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: 248, height: 58)
        .background(
            VisualEffectBlur(material: .hudWindow, blendingMode: .withinWindow)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
    }
}

/// Non-activating, click-through translucent floating HUD panel matching macOS aesthetics.
@MainActor
public final class HUDWindowController {
    private let viewModel = HUDViewModel()
    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?
    private let visibleDuration: TimeInterval = 1.15

    public init() {}

    public func show(kind: HUDKind, level: Double, isMuted: Bool = false) {
        let clamped = min(max(level, 0.0), 1.0)
        viewModel.kind = kind
        viewModel.level = clamped
        viewModel.isMuted = isMuted

        let hudPanel = ensurePanel()
        position(panel: hudPanel, for: kind)

        hideWorkItem?.cancel()

        if !hudPanel.isVisible {
            hudPanel.alphaValue = 0.0
            hudPanel.orderFrontRegardless()
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            hudPanel.animator().alphaValue = 1.0
        }

        let work = DispatchWorkItem { [weak self] in
            self?.fadeOut()
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + visibleDuration, execute: work)
    }

    public func hideImmediately() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        panel?.orderOut(nil)
    }

    private func fadeOut() {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, let panel = self.panel, panel.alphaValue <= 0.01 else { return }
                panel.orderOut(nil)
            }
        })
    }

    private func ensurePanel() -> NSPanel {
        if let panel {
            return panel
        }

        let size = NSSize(width: 248, height: 58)
        let newPanel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.ignoresMouseEvents = true
        newPanel.level = .statusBar
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        newPanel.isMovable = false
        newPanel.hidesOnDeactivate = false

        let hostingView = NSHostingView(rootView: HUDContentView(model: viewModel))
        hostingView.frame = NSRect(origin: .zero, size: size)
        newPanel.contentView = hostingView

        panel = newPanel
        return newPanel
    }

    private func position(panel: NSPanel, for kind: HUDKind) {
        let targetScreen: NSScreen? = {
            if kind == .brightness,
               let builtin = NSScreen.screens.first(where: { screen in
                   guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                       return false
                   }
                   return CGDisplayIsBuiltin(id) != 0
               }) {
                return builtin
            }
            let mouseLocation = NSEvent.mouseLocation
            if let underMouse = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
                return underMouse
            }
            return NSScreen.main ?? NSScreen.screens.first
        }()

        guard let screen = targetScreen else { return }
        let frame = screen.visibleFrame
        let x = frame.midX - (panel.frame.width / 2.0)
        let y = frame.minY + 64.0
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }
}
