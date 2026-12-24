import AppKit
import CoreGraphics
import Foundation

/// Posts native macOS `NSSystemDefined` subtype-8 media key events with `Shift + Option`
/// to trigger quarter-step (`1/64`) volume & brightness adjustments and display the native macOS HUD.
///
/// Requires Accessibility permission (`AXIsProcessTrusted()`) to post HID events.
public final class NativeMediaKeyController {
    // From IOKit/hidsystem/ev_keymap.h
    private static let keySoundUp: Int32 = 0
    private static let keySoundDown: Int32 = 1
    private static let keyBrightnessUp: Int32 = 2
    private static let keyBrightnessDown: Int32 = 3

    private static let subtypeAuxControl: Int16 = 8

    public init() {}

    public func adjustVolume(steps: Int) -> Bool {
        guard steps != 0 else { return true }
        let key = steps > 0 ? Self.keySoundUp : Self.keySoundDown
        return postQuarterSteps(key: key, count: abs(steps))
    }

    public func adjustBrightness(steps: Int) -> Bool {
        guard steps != 0 else { return true }
        let key = steps > 0 ? Self.keyBrightnessUp : Self.keyBrightnessDown
        return postQuarterSteps(key: key, count: abs(steps))
    }

    private func postQuarterSteps(key: Int32, count: Int) -> Bool {
        guard AXIsProcessTrusted() else { return false }

        let capped = min(count, 6)
        for _ in 0..<capped {
            guard postKey(key: key, isDown: true),
                  postKey(key: key, isDown: false) else {
                return false
            }
        }
        return true
    }

    private func postKey(key: Int32, isDown: Bool) -> Bool {
        let keyState: Int32 = isDown ? 0xA00 : 0xB00
        let flags = NSEvent.ModifierFlags(rawValue: UInt(keyState))
        let data1 = Int((key << 16) | keyState)

        guard let event = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: Self.subtypeAuxControl,
            data1: data1,
            data2: -1
        ), let cgEvent = event.cgEvent else {
            return false
        }

        // Shift + Option triggers macOS's smooth 1/64 quarter-step native HUD adjustment.
        cgEvent.flags = [.maskShift, .maskAlternate]
        cgEvent.post(tap: .cghidEventTap)
        return true
    }
}
