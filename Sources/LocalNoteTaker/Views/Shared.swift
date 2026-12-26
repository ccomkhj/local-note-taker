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

extension View {
    /// Sets what was typed apart from what was said.
    func jottingBox(padding: CGFloat) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.yellow.opacity(0.13)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.yellow.opacity(0.4)))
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

/// Every language, the ones used on this Mac first.
struct LanguageList<Row: View>: View {
    @ObservedObject var model: AppModel
    var chosen: [String]
    @ViewBuilder var row: (_ id: String, _ name: String) -> Row

    var body: some View {
        let preferred = Locale.preferredLanguages.map { Locale(identifier: $0).language.languageCode?.identifier }
        let all = model.languages.map { (id: $0.identifier(.bcp47), code: $0.language.languageCode?.identifier) }
        let top = chosen + all.filter { !chosen.contains($0.id) && preferred.contains($0.code) }.map(\.id)
        ForEach(top, id: \.self) { row($0, Self.name($0)) }
        Divider()
        ForEach(all.map(\.id).filter { !top.contains($0) }, id: \.self) { row($0, Self.name($0)) }
    }
    static func name(_ id: String) -> String { Transcriber.displayName(Locale(identifier: id)) }
}

/// Choose the languages of your calls. With more than one, the app finds out which is being spoken.
struct LanguagesMenu: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: Settings
    /// Every one costs a try at the start of a recording, and macOS allows an app only a few.
    static let most = 4

    var body: some View {
        Menu {
            LanguageList(model: model, chosen: settings.languages) { id, name in
                let on = settings.languages.contains(id)
                Toggle(name, isOn: .init(get: { on }, set: { $0 ? settings.languages.append(id) : settings.languages.removeAll { $0 == id } }))
                    .disabled(on ? settings.languages.count == 1 : settings.languages.count >= Self.most)
            }
        } label: {
            Text(settings.languages.count == 1 ? LanguageList<EmptyView>.name(settings.languages[0])
                 : settings.languages.map { Locale.current.localizedString(forLanguageCode: Locale(identifier: $0).language.languageCode?.identifier ?? $0) ?? $0 }.joined(separator: ", "))
        }
        .accessibilityLabel("Languages")
    }
}
