import AppKit
import EdgeGestureCore
import Foundation
import SwiftUI

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = AppController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stop()
    }
}

private struct MenuBarLabelView: View {
    @ObservedObject var controller: AppController

    var body: some View {
        Image(systemName: controller.settings.isEnabled ? "rectangle.split.3x1.fill" : "rectangle.split.3x1")
            .accessibilityLabel("BetterMacTrackpad")
    }
}

private struct BetterMacTrackpadApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(controller: appDelegate.controller)
        } label: {
            MenuBarLabelView(controller: appDelegate.controller)
        }
        .menuBarExtraStyle(.window)
    }
}

@main
enum MainEntrypoint {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())

        if args.contains("--help") || args.contains("-h") {
            printUsage()
            return
        }

        if args.contains("--diagnose") {
            runDiagnostics()
            return
        }

        // Start as a menu bar utility (no Dock icon) even when launched directly as a binary.
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        BetterMacTrackpadApp.main()
    }

    private static func printUsage() {
        print(
            """
            BetterMacTrackpad — Single-finger trackpad edge sliders for Apple Silicon Macs

            Usage:
              BetterMacTrackpad              Launch menu bar app
              BetterMacTrackpad --diagnose   Stream live trackpad coordinates & capability diagnostics
              BetterMacTrackpad --help       Show this help message
            """
        )
    }

    private static func runDiagnostics() {
        print("BetterMacTrackpad Diagnostics (15s live stream — slide on left/right trackpad edges)")
        print("Accessibility trusted: \(CursorSuppressor.isAccessibilityTrusted(prompt: false))")

        let volume = VolumeController().status()
        print("Audio output: \(volume.name) | controllable=\(volume.isControllable) | level=\(Int((volume.volume * 100).rounded()))% | muted=\(volume.isMuted)")

        let brightness = BrightnessController().status()
        print("Built-in display brightness: available=\(brightness.isAvailable) | level=\(Int((brightness.brightness * 100).rounded()))% | reason=\(brightness.reason ?? "none")")

        let engine = MultitouchEngine()
        let gestureEngine = EdgeGestureEngine(settings: EdgeSettings())
        let lock = NSLock()
        var lastPrint = Date.distantPast

        engine.setFrameHandler { frame in
            let events = gestureEngine.process(frame: frame)
            let active = frame.touches.filter { $0.phase.isActiveContact }
            let now = Date()

            lock.lock()
            let shouldPrint = !events.isEmpty || (!active.isEmpty && now.timeIntervalSince(lastPrint) >= 0.12)
            if shouldPrint { lastPrint = now }
            lock.unlock()

            guard shouldPrint else { return }

            let touchSummary = active.map { t in
                let zone = gestureEngine.classifyZone(x: t.x).rawValue
                return String(format: "id=%d x=%.3f y=%.3f size=%.2f zone=%@", t.id, t.x, t.y, t.size, zone)
            }.joined(separator: " | ")

            let eventSummary = events.map { String(describing: $0) }.joined(separator: ", ")
            if !eventSummary.isEmpty {
                print("[EVENT] \(eventSummary) :: \(touchSummary)")
            } else {
                print("[TOUCH] \(touchSummary)")
            }
            fflush(stdout)
        }

        let started = engine.start()
        let diag = engine.diagnostics
        print("Multitouch started=\(started) | frameworkLoaded=\(diag.frameworkLoaded) | devices=\(diag.deviceCount) | builtIn=\(diag.builtInDeviceCount) | layout=\(diag.layoutStatus.rawValue)")
        if let err = diag.lastError {
            print("Error: \(err)")
        }

        RunLoop.main.run(until: Date().addingTimeInterval(15.0))
        engine.stop()

        let finalDiag = engine.diagnostics
        print("Done. framesProcessed=\(finalDiag.framesProcessed) | finalLayout=\(finalDiag.layoutStatus.rawValue)")
    }
}
