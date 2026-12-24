import AppKit
import CoreAudio

/// Which app is on a call right now, judged by who is using the microphone. That's how a recording gets its name,
/// and how the app notices that a call is over.
enum CallApps {
    private static let names: [(prefix: String, name: String)] = [
        ("us.zoom.", "Zoom"), ("com.tinyspeck.slackmacgap", "Slack"), ("com.microsoft.teams", "Teams"),
        ("com.cisco.webex", "Webex"), ("Cisco-Systems.Spark", "Webex"), ("com.apple.FaceTime", "FaceTime"),
        ("com.apple.avconferenced", "FaceTime"), ("com.hnc.Discord", "Discord"), ("net.whatsapp", "WhatsApp"),
        ("com.google.Chrome", "Chrome"), ("com.apple.WebKit", "Safari"), ("com.apple.Safari", "Safari"),
        ("company.thebrowser", "Arc"), ("com.microsoft.edgemac", "Edge"), ("com.brave.Browser", "Brave"),
        ("org.mozilla.firefox", "Firefox"), ("ru.keepcoder.Telegram", "Telegram"), ("org.whispersystems.signal", "Signal"),
        ("com.kakao", "KakaoTalk"), ("com.vivaldi", "Vivaldi"), ("com.operasoftware", "Opera"),
    ]
    /// Things that hold the microphone without being a call.
    private static let ignored = ["com.apple.corespeech", "com.apple.siri", "com.apple.assistant", "com.apple.SpeechRecognitionCore",
                                  "com.apple.speech", "com.apple.controlcenter", "com.apple.systempreferences", "com.apple.SoundAnalysis"]

    /// `knownOnly` leaves out apps that may use the microphone for something else, such as dictation.
    static func current(knownOnly: Bool = false) -> String? {
        if let pretended { return try? String(contentsOfFile: pretended, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) }
        let me = getpid()
        for p in AudioObjectID.system.readObjects(kAudioHardwarePropertyProcessObjectList) {
            guard p.read(kAudioProcessPropertyIsRunningInput, default: UInt32(0)) == 1,
                  let pid = p.read(kAudioProcessPropertyPID, default: pid_t(0)), pid != me else { continue }
            let bundle = p.readString(kAudioProcessPropertyBundleID) ?? ""
            if ignored.contains(where: { bundle.lowercased().hasPrefix($0.lowercased()) }) { continue }
            if let n = names.first(where: { bundle.lowercased().hasPrefix($0.prefix.lowercased()) }) { return n.name }
            if !knownOnly, let n = NSRunningApplication(processIdentifier: pid)?.localizedName { return n }
        }
        return nil
    }

    /// For tests, `--pretend-call file`: the call app is whatever the file says, and the call is over when it's gone.
    private static let pretended: String? = {
        let a = CommandLine.arguments
        return a.firstIndex(of: "--pretend-call").flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil }
    }()

    /// Is anything besides this app making sound?
    static func isAnythingPlaying() -> Bool {
        let me = getpid()
        return AudioObjectID.system.readObjects(kAudioHardwarePropertyProcessObjectList).contains {
            $0.read(kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) == 1
                && $0.read(kAudioProcessPropertyPID, default: pid_t(0)) != me
        }
    }
}
