import AppKit
import CoreAudio
import NotesCore

/// Which app is on a call right now, judged by who is using the microphone and who makes sound. That's how a recording gets
/// its name, and how the app notices that a call is over.
enum CallApps {
    private static let names: [(prefix: String, name: String)] = [
        ("us.zoom.", "Zoom"), ("com.tinyspeck.slackmacgap", "Slack"), ("com.microsoft.teams", "Teams"),
        ("com.cisco.webex", "Webex"), ("Cisco-Systems.Spark", "Webex"), ("com.apple.FaceTime", "FaceTime"),
        ("com.apple.avconferenced", "FaceTime"), ("com.hnc.Discord", "Discord"), ("net.whatsapp", "WhatsApp"),
        ("com.google.Chrome", "Chrome"), ("com.apple.WebKit", "Safari"), ("com.apple.Safari", "Safari"),
        ("company.thebrowser", "Arc"), ("com.microsoft.edgemac", "Edge"), ("com.brave.Browser", "Brave"),
        ("org.mozilla.firefox", "Firefox"), ("org.mozilla.plugincontainer", "Firefox"), ("ru.keepcoder.Telegram", "Telegram"), ("org.whispersystems.signal", "Signal"),
        ("com.kakao", "KakaoTalk"), ("com.vivaldi", "Vivaldi"), ("com.operasoftware", "Opera"),
    ]
    /// Things that hold the microphone without being a call.
    private static let ignored = ["com.apple.corespeech", "com.apple.siri", "com.apple.assistant", "com.apple.SpeechRecognitionCore",
                                  "com.apple.speech", "com.apple.controlcenter", "com.apple.systempreferences", "com.apple.SoundAnalysis"]

    /// What all processes besides this one are doing.
    static func look() -> SoundUse {
        var use = SoundUse()
        if let pretended {
            if let app = try? String(contentsOfFile: pretended, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) { use.add(.init(app), records: true, plays: true) }
            return use
        }
        let me = getpid()
        for p in AudioObjectID.system.readObjects(kAudioHardwarePropertyProcessObjectList) {
            let records = p.read(kAudioProcessPropertyIsRunningInput, default: UInt32(0)) == 1, plays = p.read(kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) == 1
            guard records || plays, let pid = p.read(kAudioProcessPropertyPID, default: pid_t(0)), pid != me else { continue }
            use.add(app(pid, p.readString(kAudioProcessPropertyBundleID) ?? ""), records: records, plays: plays)
        }
        return use
    }

    private static func app(_ pid: pid_t, _ bundle: String) -> SoundUse.App? {
        func isIn(_ prefix: String) -> Bool { bundle.lowercased().hasPrefix(prefix.lowercased()) }
        if ignored.contains(where: isIn) { return nil }
        if let n = names.first(where: { isIn($0.prefix) }) { return .init(n.name) }
        return NSRunningApplication(processIdentifier: pid)?.localizedName.map { .init($0, isCallApp: false) }
    }

    /// For tests, `--pretend-call file`: the app in the file is on a call, and the call is over when the file is gone.
    private static let pretended: String? = {
        let a = CommandLine.arguments
        return a.firstIndex(of: "--pretend-call").flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil }
    }()
}
