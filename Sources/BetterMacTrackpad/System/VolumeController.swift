import AudioToolbox
import CoreAudio
import EdgeGestureCore
import Foundation

/// Status snapshot for the current macOS default audio output device.
public struct AudioDeviceStatus: Sendable {
    public let name: String
    public let isControllable: Bool
    public let volume: Double
    public let isMuted: Bool
}

/// Controls the default macOS audio output device volume and mute state via Core Audio.
public final class VolumeController {
    public init() {}

    public func status() -> AudioDeviceStatus {
        guard let deviceID = defaultOutputDeviceID() else {
            return AudioDeviceStatus(name: "No Output", isControllable: false, volume: 0, isMuted: false)
        }
        let name = deviceName(for: deviceID) ?? "Output Device"
        let vol = readVolume(on: deviceID)
        let muted = readMute(on: deviceID)
        return AudioDeviceStatus(
            name: name,
            isControllable: vol != nil,
            volume: Double(vol ?? 0),
            isMuted: muted
        )
    }

    public func currentVolume() -> Double? {
        guard let deviceID = defaultOutputDeviceID(),
              let vol = readVolume(on: deviceID) else {
            return nil
        }
        return Double(vol)
    }

    public func isMuted() -> Bool {
        guard let deviceID = defaultOutputDeviceID() else { return false }
        return readMute(on: deviceID)
    }

    /// Applies a relative volume delta and returns the resulting clamped level (`0...1`),
    /// or `nil` if the active output device has no main volume control.
    @discardableResult
    public func adjust(by delta: Double) -> Double? {
        guard let deviceID = defaultOutputDeviceID(),
              let current = readVolume(on: deviceID) else {
            return nil
        }

        let target = Float32(EdgeSettings.clamp(Double(current) + delta, min: 0.0, max: 1.0))
        if delta > 0 && readMute(on: deviceID) {
            setMute(false, on: deviceID)
        }
        guard setVolume(target, on: deviceID) else {
            return nil
        }
        return Double(target)
    }

    @discardableResult
    public func setVolume(_ value: Double) -> Bool {
        guard let deviceID = defaultOutputDeviceID() else { return false }
        let clamped = Float32(EdgeSettings.clamp(value, min: 0.0, max: 1.0))
        return setVolume(clamped, on: deviceID)
    }

    private var savedPreMuteVolume: Float32 = 0.25

    @discardableResult
    public func toggleMute() -> (volume: Double, isMuted: Bool)? {
        guard let deviceID = defaultOutputDeviceID() else { return nil }
        if hasMuteProperty(on: deviceID) {
            let nextMuted = !readMute(on: deviceID)
            setMute(nextMuted, on: deviceID)
            let confirmedMuted = readMute(on: deviceID)
            let vol = Double(readVolume(on: deviceID) ?? 0)
            return (volume: vol, isMuted: confirmedMuted)
        }

        // Software mute fallback for devices without kAudioDevicePropertyMute.
        guard let current = readVolume(on: deviceID) else { return nil }
        if current > 0.001 {
            savedPreMuteVolume = current
            _ = setVolume(0.0, on: deviceID)
            return (volume: 0.0, isMuted: true)
        } else {
            let restore = max(savedPreMuteVolume, 0.15)
            _ = setVolume(restore, on: deviceID)
            return (volume: Double(restore), isMuted: false)
        }
    }

    private func defaultOutputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != AudioDeviceID(kAudioObjectUnknown) else {
            return nil
        }
        return deviceID
    }

    private func readVolume(on deviceID: AudioDeviceID) -> Float32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else {
            return nil
        }
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &volume)
        guard status == noErr else {
            return nil
        }
        return volume
    }

    private func setVolume(_ volume: Float32, on deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else {
            return false
        }
        var value = volume
        let size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value)
        return status == noErr
    }

    private func hasMuteProperty(on deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        return AudioObjectHasProperty(deviceID, &address)
    }

    private func readMute(on deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else {
            return false
        }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted)
        return status == noErr && muted != 0
    }

    private func setMute(_ muted: Bool, on deviceID: AudioDeviceID) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return }
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value)
    }

    private func deviceName(for deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfName) { pointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let unwrapped = cfName else {
            return nil
        }
        return unwrapped.takeRetainedValue() as String
    }
}
