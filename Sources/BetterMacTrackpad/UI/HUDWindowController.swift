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
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

private struct ClearGlassCapsuleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.clear, in: .capsule)
        } else {
            fallbackGlass(content)
        }
        #else
        fallbackGlass(content)
        #endif
    }

    @ViewBuilder
    private func fallbackGlass(_ content: Content) -> some View {
        content
            .background(
                ZStack {
                    VisualEffectBlur(material: .underWindowBackground, blendingMode: .behindWindow)
                    Color.white.opacity(0.06)
                }
            )
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.60),
                                Color.white.opacity(0.14),
                                Color.white.opacity(0.30)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1.1
                    )
            )
    }
}

private struct HUDContentView: View {
    @ObservedObject var model: HUDViewModel
    private let segments = 16

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: model.symbolName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.white)
                .shadow(color: Color.black.opacity(0.28), radius: 2, y: 1)
                .frame(width: 24, height: 24)

            if model.kind == .volume && model.isMuted {
                Text("Muted")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .shadow(color: Color.black.opacity(0.25), radius: 1.5, y: 0.5)

                HStack(spacing: 3) {
                    ForEach(0..<segments, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Color.white.opacity(0.20))
                            .frame(height: 5.5)
                    }
                }
            } else {
                HStack(spacing: 3) {
                    let exactFilled = model.level * Double(segments)
                    ForEach(0..<segments, id: \.self) { index in
                        let fillFraction = min(max(exactFilled - Double(index), 0.0), 1.0)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Color.white.opacity(0.28))
                            .overlay(alignment: .leading) {
                                if fillFraction > 0 {
                                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .fill(Color.white)
                                        .scaleEffect(x: fillFraction, y: 1.0, anchor: .leading)
                                }
                            }
                            .frame(height: 5.5)
                    }
                }
                .shadow(color: Color.black.opacity(0.22), radius: 1.5, y: 0.5)
            }
        }
        .padding(.horizontal, 18)
        .frame(width: 280, height: 52)
        .modifier(ClearGlassCapsuleModifier())
    }
}

/// Non-activating, click-through top-center Liquid Glass pill HUD matching macOS's native HUD.
@MainActor
public final class HUDWindowController {
    private let viewModel = HUDViewModel()
    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?
    private var fadeGeneration: UInt64 = 0
    private var lastDisplayedKind: HUDKind?
    private var lastUpdateTime: TimeInterval = 0
    private var isFadingOut = false
    private let visibleDuration: TimeInterval = 1.15

    public init() {}

    public func show(kind: HUDKind, level: Double, isMuted: Bool = false) {
        let clamped = min(max(level, 0.0), 1.0)
        let now = ProcessInfo.processInfo.systemUptime

        // Throttle redundant SwiftUI re-renders to ~60 Hz unless kind/mute changed.
        let kindChanged = (viewModel.kind != kind || viewModel.isMuted != isMuted)
        if !kindChanged && (now - lastUpdateTime) < 0.016 && abs(clamped - viewModel.level) < 0.005 {
            return
        }
        lastUpdateTime = now

        viewModel.kind = kind
        viewModel.level = clamped
        viewModel.isMuted = isMuted

        let hudPanel = ensurePanel()
        let needsShow = !hudPanel.isVisible || isFadingOut || lastDisplayedKind != kind

        hideWorkItem?.cancel()

        if needsShow {
            fadeGeneration &+= 1
            isFadingOut = false
            lastDisplayedKind = kind
            position(panel: hudPanel, for: kind)

            if hudPanel.alphaValue < 0.99 {
                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = 0.0
                hudPanel.animator().alphaValue = 1.0
                NSAnimationContext.endGrouping()
                hudPanel.alphaValue = 1.0
            }

            if !hudPanel.isVisible {
                hudPanel.orderFrontRegardless()
            }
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
        fadeGeneration &+= 1
        isFadingOut = false
        lastDisplayedKind = nil
        panel?.orderOut(nil)
    }

    private func fadeOut() {
        guard let panel else { return }
        let generation = fadeGeneration
        isFadingOut = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self,
                      self.fadeGeneration == generation,
                      let panel = self.panel else { return }
                self.isFadingOut = false
                self.lastDisplayedKind = nil
                panel.orderOut(nil)
            }
        })
    }

    private func ensurePanel() -> NSPanel {
        if let panel {
            return panel
        }

        let size = NSSize(width: 280, height: 52)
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
