import NotesCore
import SwiftUI

extension Transcript {
    /// Each speaker keeps one colour throughout a note; you are always the accent colour.
    func color(of id: String) -> Color {
        if id == Speaker.meID { return .accentColor }
        let palette: [Color] = [.orange, .green, .purple, .pink, .teal, .brown, .indigo, .yellow]
        let others = speakers.filter { !$0.isMe }.map(\.id)
        return palette[(others.firstIndex(of: id) ?? 0) % palette.count]
    }
}

struct Avatar: View {
    var name: String
    var color: Color
    var size: CGFloat = 26
    private var initials: String {
        if name.hasPrefix("Speaker "), let n = Int(name.dropFirst(8)) { return String(n) }
        return name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }
    var body: some View {
        Text(initials)
            .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(Circle().fill(color.opacity(0.18)))
            .accessibilityHidden(true)
    }
}

struct LanguagePicker: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: Settings
    var compact = false

    /// The languages you use on this Mac come first.
    private var groups: (mine: [Locale], rest: [Locale]) {
        let preferred = Locale.preferredLanguages.map { Locale(identifier: $0).language.languageCode?.identifier }
        let mine = model.languages.filter { preferred.contains($0.language.languageCode?.identifier) || $0.identifier(.bcp47) == settings.language }
        return (mine, model.languages.filter { l in !mine.contains(l) })
    }

    var body: some View {
        let g = groups
        Picker("Language", selection: $settings.language) {
            if !model.languages.contains(where: { $0.identifier(.bcp47) == settings.language }) {
                Text(Transcriber.displayName(settings.locale)).tag(settings.language)
            }
            Section { ForEach(g.mine, id: \.identifier) { row($0) } }
            Section { ForEach(g.rest, id: \.identifier) { row($0) } }
        }
    }
    private func row(_ l: Locale) -> some View { Text(Transcriber.displayName(l)).tag(l.identifier(.bcp47)) }
}
