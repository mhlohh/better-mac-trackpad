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
}

private struct VisualEffectBlur: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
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
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(model.isMuted && model.kind == .volume ? Color.white.opacity(0.55) : Color.white)
                .frame(width: 22, height: 22)

            HStack(spacing: 2.5) {
                let exactFilled = (model.isMuted && model.kind == .volume) ? 0.0 : model.level * Double(segments)
                ForEach(0..<segments, id: \.self) { index in
                    let fillFraction = min(max(exactFilled - Double(index), 0.0), 1.0)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(Color.white.opacity(0.24))
                            if fillFraction > 0 {
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .fill(Color.white)
                                    .frame(width: geo.size.width * fillFraction)
                            }
                        }
                    }
                    .frame(height: 4.5)
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(width: 272, height: 42)
        .background(
            ZStack {
                VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
                Color.black.opacity(0.18)
            }
        )
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.45), Color.white.opacity(0.14)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
    }
}

/// Non-activating, click-through top-center Liquid Glass pill HUD matching macOS's native HUD.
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
            ctx.duration = 0.10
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

        let size = NSSize(width: 272, height: 42)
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
        let y = frame.maxY - panel.frame.height - 10.0
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }
}
