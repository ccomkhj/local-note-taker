import NotesCore
import SwiftUI

/// The open tasks of all reports, by meeting. They live in the report files; this only shows and ticks them.
struct TasksView: View {
    @ObservedObject var model: AppModel
    @State private var tasks: [UUID: [ReportTask]] = [:]
    /// Ticked off just now. They stay until you come back, so that a wrong click can be undone.
    @State private var ticked: [UUID: Set<ReportTask.ID>] = [:]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                Text("Open tasks").font(.system(size: 24, weight: .bold))
                ForEach(model.notes.filter { tasks[$0.id]?.isEmpty == false }) { n in
                    VStack(alignment: .leading, spacing: 8) {
                        Button { model.selection = n.id } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(n.title).font(.headline)
                                Text(n.startedAt.formatted(date: .long, time: .shortened)).font(.callout).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help("Open this meeting")
                        ForEach(tasks[n.id] ?? []) { row($0, n) }
                    }
                }
            }
            .padding(.horizontal, 28).padding(.vertical, 20)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(.background)
        .overlay {
            if tasks.values.allSatisfy(\.isEmpty) {
                ContentUnavailableView("No open tasks", systemImage: "checklist", description: Text("When a report has things to do, you find them here until they're ticked off."))
            }
        }
        .onAppear(perform: load)
        .onChange(of: model.notes) { load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in load() } // edited in another app?
    }

    private func row(_ t: ReportTask, _ n: Transcript) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle(t.what, isOn: .init(get: { t.isDone }, set: { done in
                ticked[n.id, default: []].insert(t.id)
                model.set(t.id, done: done, in: n.id)
                load()
            }))
            .toggleStyle(.checkbox).labelsHidden()
            Button { model.selection = n.id } label: {
                (Text(t.who.map { $0 + "  " } ?? "").fontWeight(.semibold).foregroundStyle(t.isNobodys ? .secondary : .primary) + Text(inlineMarkdown(t.what)))
                    .strikethrough(t.isDone).opacity(t.isDone ? 0.5 : 1)
                    .multilineTextAlignment(.leading).lineSpacing(3).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Open this meeting")
        }
    }

    private func load() {
        tasks = Dictionary(uniqueKeysWithValues: model.notes.map { n in
            (n.id, model.store.tasks(of: n).filter { !$0.isDone || ticked[n.id]?.contains($0.id) == true })
        })
    }
}
