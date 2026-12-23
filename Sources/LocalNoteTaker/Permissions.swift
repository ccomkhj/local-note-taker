import AVFoundation
import AppKit

enum Permission { case granted, denied, unknown }

enum Permissions {
    static var microphone: Permission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .unknown
        default: .denied
        }
    }
    static func requestMicrophone() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }

    /// macOS has no public way to ask about "System Audio Recording"; without it the audio is silently blank. These
    /// two private calls are what other audio apps use. If they ever disappear the answer is just "unknown", and
    /// macOS shows its own prompt on first use.
    static var systemAudio: Permission {
        guard let f = symbol("TCCAccessPreflight") else { return .unknown }
        let preflight = unsafeBitCast(f, to: (@convention(c) (CFString, CFDictionary?) -> Int).self)
        switch preflight(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }
    static func requestSystemAudio() async -> Bool {
        guard let f = symbol("TCCAccessRequest") else { return true }
        let request = unsafeBitCast(f, to: (@convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void).self)
        return await withCheckedContinuation { c in request(service, nil) { c.resume(returning: $0) } }
    }

    static func openSettings(systemAudio: Bool) {
        let pane = systemAudio ? "Privacy_AudioCapture" : "Privacy_Microphone"
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? { handle.flatMap { dlsym($0, name) } }
}
