import Foundation
import NotesCore
import ServiceManagement
import SwiftUI

/// Everything the user can change, stored in the app's defaults.
@MainActor
final class Settings: ObservableObject {
    private let d: UserDefaults

    @Published var shortcut: Shortcut { didSet { save(shortcut, "shortcut") } }
    /// The languages spoken in the user's calls, the usual one first. Never empty.
    @Published var languages: [String] { didSet { d.set(languages, forKey: "languages") } }
    @Published var myName: String { didSet { d.set(myName, forKey: "myName") } }
    @Published var microphone: String? { didSet { d.set(microphone, forKey: "microphone") } }
    @Published var folder: URL { didSet { d.set(folder.path, forKey: "folder") } }
    @Published var vocabulary: String { didSet { d.set(vocabulary, forKey: "vocabulary") } }
    @Published var stopWhenCallEnds: Bool { didSet { d.set(stopWhenCallEnds, forKey: "stopWhenCallEnds") } }
    @Published var offerOnCall: Bool { didSet { d.set(offerOnCall, forKey: "offerOnCall") } }
    @Published var openWhenDone: Bool { didSet { d.set(openWhenDone, forKey: "openWhenDone") } }
    @Published var copyWhenDone: Bool { didSet { d.set(copyWhenDone, forKey: "copyWhenDone") } }
    @Published var showPanel: Bool { didSet { d.set(showPanel, forKey: "showPanel") } }
    @Published var playSounds: Bool { didSet { d.set(playSounds, forKey: "playSounds") } }
    @Published var reportWhenDone: Bool { didSet { d.set(reportWhenDone, forKey: "reportWhenDone"); if reportWhenDone { agreedToReports = true } } }
    /// What writes the reports: gets template and transcript on its input, answers with the report.
    @Published var reportCommand: String { didSet { d.set(reportCommand, forKey: "reportCommand") } }
    /// Whether the user knows that a report means sending the transcript to Claude.
    @Published var agreedToReports: Bool { didSet { d.set(agreedToReports, forKey: "agreedToReports") } }
    @Published var didSetUp: Bool { didSet { d.set(didSetUp, forKey: "didSetUp") } }

    var displayName: String {
        let n = myName.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? "Me" : n
    }
    var words: [String] {
        vocabulary.split(whereSeparator: { $0 == "," || $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    init(_ d: UserDefaults = .standard) {
        self.d = d
        shortcut = d.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .standard
        let l = d.stringArray(forKey: "languages") ?? []
        languages = l.isEmpty ? [Locale(identifier: Locale.preferredLanguages.first ?? "en-US").identifier(.bcp47)] : l
        myName = d.string(forKey: "myName") ?? NSFullUserName().split(separator: " ").first.map(String.init) ?? "Me"
        microphone = d.string(forKey: "microphone")
        folder = d.string(forKey: "folder").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Meeting Notes", isDirectory: true)
        vocabulary = d.string(forKey: "vocabulary") ?? ""
        stopWhenCallEnds = d.object(forKey: "stopWhenCallEnds") as? Bool ?? true
        offerOnCall = d.object(forKey: "offerOnCall") as? Bool ?? true
        openWhenDone = d.object(forKey: "openWhenDone") as? Bool ?? true
        copyWhenDone = d.bool(forKey: "copyWhenDone")
        showPanel = d.object(forKey: "showPanel") as? Bool ?? true
        playSounds = d.object(forKey: "playSounds") as? Bool ?? true
        reportWhenDone = d.bool(forKey: "reportWhenDone")
        reportCommand = d.string(forKey: "reportCommand") ?? Report.standardCommand
        agreedToReports = d.bool(forKey: "agreedToReports")
        didSetUp = d.bool(forKey: "didSetUp")
    }

    private func save<T: Encodable>(_ v: T, _ key: String) { d.set(try? JSONEncoder().encode(v), forKey: key) }

    var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do { newValue ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() } catch {
                log.error("login item: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
