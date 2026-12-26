import NotesCore
import SwiftUI

/// Draws a report. Knows the Markdown that reports are made of, not all there is.
struct ReportView: View {
    var text: String
    /// Already on screen, so not needed again.
    var title = ""

    private var blocks: [Report.Block] {
        let all = Report.blocks(text)
        return Report.title(of: text) == title ? Array(all.dropFirst()) : all
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in block(b) }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func block(_ b: Report.Block) -> some View {
        switch b {
        case .heading(let level, let s):
            Text(inlineMarkdown(s)).font(.system(size: level == 1 ? 20 : level == 2 ? 16 : 14, weight: .semibold)).padding(.top, level == 1 ? 0 : 12)
        case .text(let s):
            Text(inlineMarkdown(s)).lineSpacing(3)
        case .item(let level, let mark, let s):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(mark).foregroundStyle(.secondary).monospacedDigit()
                Text(inlineMarkdown(s)).lineSpacing(3)
            }
            .padding(.leading, CGFloat(level) * 20)
        case .quote(let s):
            Text(inlineMarkdown(s)).foregroundStyle(.secondary).padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 3) }
        case .code(let s):
            Text(s).font(.system(.callout, design: .monospaced)).padding(10).background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
        case .table(let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, cells in
                    GridRow { ForEach(Array(cells.enumerated()), id: \.offset) { _, c in Text(inlineMarkdown(c)).fontWeight(i == 0 ? .semibold : .regular) } }
                }
            }
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }
}

func inlineMarkdown(_ s: String) -> AttributedString {
    (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
}

/// The instructions Claude gets with every transcript.
struct TemplateEditor: View {
    @ObservedObject var model: AppModel
    var close: () -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Report template").font(.headline)
            Text("These instructions go to Claude together with the transcript and the notes you typed. Say what your reports should contain and how they should look.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text).font(.system(size: 12, design: .monospaced)).frame(minHeight: 380)
                .overlay { RoundedRectangle(cornerRadius: 4).stroke(.quaternary) }
            HStack {
                Button("Standard Text") { text = AppModel.standardTemplate }.disabled(text == AppModel.standardTemplate)
                Spacer()
                Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button("Save") { model.template = text; close() }.keyboardShortcut("s")
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 640, height: 560)
        .onAppear { text = model.template }
    }
}
