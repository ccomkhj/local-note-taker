import Foundation
import Testing
@testable import NotesCore

@Suite struct ReportTasks {
    /// "who|what", with an x in front if it's done.
    private func read(_ report: String) -> [String] {
        ReportTask.all(in: report).map { ($0.isDone ? "x " : "") + ($0.who ?? "-") + "|" + $0.what }
    }

    @Test func readsTheStandardTemplate() {
        #expect(read("""
        # Release

        ## Decisions
        - Ship on Thursday.

        ## To do
        - [ ] **Anna**: write the **short** guide, by Friday.
        - [x] **Speaker 2**: send the list.
        - [ ] **Nobody yet**: book a room.
        """) == ["Anna|write the **short** guide, by Friday.", "x Speaker 2|send the list.", "Nobody yet|book a room."])
        #expect(ReportTask.all(in: "- [ ] **Nobody yet**: x\n- [ ] **Anna**: x").map(\.isNobodys) == [true, false])
        #expect(read("# Release\n\nNothing to do.").isEmpty && read("").isEmpty)
    }

    @Test func readsOtherTemplates() {
        #expect(read("* [ ] one\n+ [X] two\n  - [ ] **Ben:** nested\n\t- [ ] __Eva__ : deeper\n- [ ] **健**：送る") == ["-|one", "x -|two", "Ben|nested", "Eva|deeper", "健|送る"])
        // Bold without a colon, or with nothing after it, isn't a name.
        #expect(read("- [ ] **Important** call back\n- [ ] **Anna**\n- [ ] **Anna**:\n- [ ] Anna: call") == ["-|**Important** call back", "-|**Anna**", "-|**Anna**:", "-|Anna: call"])
        // Broken lines belong to the task until something else begins.
        #expect(read("- [ ] **Anna**: send it\n  to Hamburg\nby Friday\n\nThat's all.\n- [ ] a\n## b\nc") == ["Anna|send it to Hamburg by Friday", "-|a"])
    }

    @Test func leavesOutWhatIsNoTask() {
        #expect(read("- [ ]\n- [ ]no space\n- [-] dropped\n- [link](x)\n[ ] no bullet\n> - [ ] quoted\ntext - [ ] inside").isEmpty)
        #expect(read("```\n- [ ] code\n```\n- [ ] a\n~~~ md\n- [ ] code\n```\n- [ ] code\n~~~\n- [ ] b\n````\n```\n- [ ] code\n````\n```inline``` text\n- [ ] c\n```\n- [ ] never closed") == ["-|a", "-|b", "-|c"])
    }

    // MARK: Ticking off

    /// A report with these bytes; `edit` happens in another app after the tasks were read.
    private func tick(_ which: Int, in report: Data, done: Bool = true, edit: Data? = nil) throws -> Data {
        let s = Storage().store()
        let t = try s.export(report: "x", for: Editing().sample()), url = s.reportURL(t)!
        try report.write(to: url)
        let task = s.tasks(of: t)[which]
        if let edit { try edit.write(to: url) }
        try s.set(task.id, done: done, in: t)
        // What's shown next is what's in the file.
        #expect(try s.tasks(of: t) == String(data: Data(contentsOf: url), encoding: .utf8).map(ReportTask.all) ?? [])
        return try Data(contentsOf: url)
    }
    private func tick(_ which: Int, in report: String, done: Bool = true, edit: String? = nil) throws -> String {
        String(decoding: try tick(which, in: Data(report.utf8), done: done, edit: edit.map { Data($0.utf8) }), as: UTF8.self)
    }

    @Test func changesOneCharacter() throws {
        #expect(try tick(1, in: "\u{FEFF}# Ü 👩‍👩‍👧\r\n\r\n* [ ] é  \r\n\t+ [ ] **Zoë**: ✅ [ ] \r\n\r\n\r\nend") == "\u{FEFF}# Ü 👩‍👩‍👧\r\n\r\n* [ ] é  \r\n\t+ [x] **Zoë**: ✅ [ ] \r\n\r\n\r\nend")
        #expect(try tick(0, in: "\u{FEFF}- [ ] first") == "\u{FEFF}- [x] first")
        #expect(try tick(0, in: "- [X] a\n- [x] b\n", done: false) == "- [ ] a\n- [x] b\n")
        #expect(try tick(0, in: "- [X] a\n") == "- [X] a\n")
    }

    @Test func findsTheLineAgain() throws {
        let r = "- [ ] a\n- [ ] b\n"
        #expect(try tick(1, in: r, edit: "# New\n\n- [ ] b\n- [ ] c\n") == "# New\n\n- [x] b\n- [ ] c\n") // moved
        #expect(try tick(1, in: r, edit: "- [ ] a\n- [ ] b by Friday\n") == "- [ ] a\n- [ ] b by Friday\n") // changed
        #expect(try tick(1, in: r, edit: "- [ ] a\n- [x] b\n") == "- [ ] a\n- [x] b\n") // ticked off already
        #expect(try tick(1, in: r, edit: "```\n- [ ] b\n```\n") == "```\n- [ ] b\n```\n") // no task any more
        #expect(try tick(1, in: r, edit: "") == "")
        // Bytes that aren't text don't shift the place.
        #expect(try tick(1, in: Data(r.utf8), edit: Data([0xFF, 0x0A]) + Data(r.utf8)) == Data([0xFF, 0x0A]) + Data("- [ ] a\n- [x] b\n".utf8))
    }

    @Test func tellsTwinsApart() throws {
        let r = "Anna:\n- [ ] call\n\nBen:\n- [ ] call\n"
        #expect(try tick(1, in: r) == "Anna:\n- [ ] call\n\nBen:\n- [x] call\n")
        #expect(try tick(1, in: "- [x] call\n- [ ] call\n") == "- [x] call\n- [x] call\n")
        #expect(try tick(0, in: r, edit: "Ben:\n- [ ] call\n") == "Ben:\n- [ ] call\n") // whose is it? Rather nobody's
    }

    @Test func withoutTheFileThereIsNothingToTick() throws {
        let s = Storage().store()
        let t = try s.export(report: "- [ ] a\n", for: Editing().sample()), task = try #require(s.tasks(of: t).first)
        try FileManager.default.removeItem(at: s.reportURL(t)!)
        #expect(s.tasks(of: t).isEmpty)
        #expect(throws: (any Error).self) { try s.set(task.id, done: true, in: t) }
        #expect(!FileManager.default.fileExists(atPath: s.reportURL(t)!.path))
    }
}
