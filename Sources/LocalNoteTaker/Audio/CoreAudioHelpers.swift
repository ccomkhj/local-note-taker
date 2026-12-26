import CoreAudio
import IOKit
import Foundation

struct AudioError: LocalizedError {
    var errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

/// Thin typed access to Core Audio object properties.
extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let none = AudioObjectID(kAudioObjectUnknown)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    func read<T>(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                 default value: T) -> T? {
        var a = Self.address(selector, scope), size = UInt32(MemoryLayout<T>.size), v = value
        let err = withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(self, &a, 0, nil, &size, $0) }
        return err == noErr ? v : nil
    }

    func readString(_ selector: AudioObjectPropertySelector) -> String? {
        var a = Self.address(selector), size = UInt32(MemoryLayout<CFString?>.size)
        var v: Unmanaged<CFString>?
        let err = withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(self, &a, 0, nil, &size, $0) }
        guard err == noErr, let v else { return nil }
        return v.takeRetainedValue() as String
    }

    func readObjects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = Self.address(selector), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: .none, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(self, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static var defaultInput: AudioObjectID? { device(kAudioHardwarePropertyDefaultInputDevice) }
    static var defaultOutput: AudioObjectID? { device(kAudioHardwarePropertyDefaultOutputDevice) }
    private static func device(_ s: AudioObjectPropertySelector) -> AudioObjectID? {
        system.read(s, default: AudioObjectID.none).flatMap { $0 == .none ? nil : $0 }
    }

    var uid: String? { readString(kAudioDevicePropertyDeviceUID) }
    var name: String? { readString(kAudioObjectPropertyName) }

    var hasInput: Bool {
        var a = Self.address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput), size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(self, &a, 0, nil, &size) == noErr && size > 0
    }

    /// Microphones to choose from.
    static var inputs: [(uid: String, name: String)] {
        system.readObjects(kAudioHardwarePropertyDevices).compactMap { d in
            guard d.hasInput, d.read(kAudioDevicePropertyTransportType, default: UInt32(0)) != kAudioDeviceTransportTypeAggregate,
                  let u = d.uid, let n = d.name else { return nil }
            return (u, n)
        }
    }

    /// The Mac's own microphone, when the usual one is a Bluetooth headset's. Not with the lid closed: that switches it off.
    static var roomInput: AudioObjectID? {
        guard let usual = defaultInput, [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(usual.transport), !isLidClosed else { return nil }
        return system.readObjects(kAudioHardwarePropertyDevices).first { $0.hasInput && $0.isBuiltIn }
    }
    var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
    private var transport: UInt32 { read(kAudioDevicePropertyTransportType, default: UInt32(0)) ?? 0 }
    private static var isLidClosed: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
    }

    static func input(uid: String) -> AudioObjectID? {
        system.readObjects(kAudioHardwarePropertyDevices).first { $0.uid == uid && $0.hasInput }
    }

    static func process(pid: pid_t) -> AudioObjectID? {
        var a = address(kAudioHardwarePropertyTranslatePIDToProcessObject), p = pid
        var o = AudioObjectID.none, size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<pid_t>.size), &p, &size, &o)
        return err == noErr && o != .none ? o : nil
    }
}

enum HostClock {
    private static let scale: Double = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return Double(t.numer) / Double(t.denom) / 1e9
    }()
    static func seconds(_ ticks: UInt64) -> Double { Double(ticks) * scale }
    static var now: Double { seconds(mach_absolute_time()) }
}
