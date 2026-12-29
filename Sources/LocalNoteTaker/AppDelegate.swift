import AppKit
import Combine
import NotesCore
import SwiftUI

/// A small window over the call. Not even a click on it takes the keyboard away from the call.
private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }

    init(_ title: String, _ view: some View) {
        let size = NSSize(width: 390, height: 66)
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        self.title = title
        contentView = NSHostingView(rootView: view)
        setContentSize(size)
        if let s = NSScreen.main?.visibleFrame { setFrameOrigin(NSPoint(x: s.maxX - frame.width - 16, y: s.maxY - frame.height - 16)) }
        orderFrontRegardless()
    }
}

/// Menu bar item, windows and app lifecycle.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var model: AppModel!
    private var status: NSStatusItem!
    private var panel: NSPanel?
    private var windows: [String: NSWindow] = [:]
    private var watching: Set<AnyCancellable> = []
    private var offer: NSPanel?
    private var countdown: NSPanel?
    private var isArmed = false
    private var recorder: Recorder { model.recorder }

    func applicationDidFinishLaunching(_ n: Notification) {
        // A second copy would fight over the shortcut and record everything twice.
        let mine = Bundle.main.bundleIdentifier ?? ""
        if let other = NSRunningApplication.runningApplications(withBundleIdentifier: mine).first(where: { $0 != .current }) {
            other.activate()
            NSApp.terminate(nil)
            return
        }
        model = AppModel()
        model.showNote = { [weak self] _ in self?.showLibrary() }
        NSApp.mainMenu = mainMenu()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.imagePosition = .imageLeading
        status.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        recorder.$state.removeDuplicates().sink { [weak self] s in self?.stateChanged(s) }.store(in: &watching)
        recorder.$elapsed.sink { [weak self] e in self?.updateIcon(self?.recorder.state ?? .idle, e) }.store(in: &watching)
        recorder.$notice.removeDuplicates().sink { [weak self] n in
            if case .failed(let s) = n, self?.recorder.state != .recording { self?.model.error = s; self?.showLibrary() }
        }.store(in: &watching)
        recorder.$stoppingIn.removeDuplicates().sink { [weak self] s in self?.showCountdown(s != nil) }.store(in: &watching)
        model.hotKeys.onArm = { [weak self] on in
            guard let self else { return }
            isArmed = on
            updateIcon(recorder.state, recorder.elapsed)
        }
        // An update may have cost the app its permissions. Better to ask now than when the next call has begun.
        if model.settings.didSetUp, Permissions.microphone != .unknown { model.applyShortcut(model.settings.shortcut) } else { showSetup() }
        // Closing the lid ends the note: whatever is said after waking up belongs to something else.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.recorder.state == .starting || self.recorder.state == .recording else { return }
                self.recorder.toggle()
            }
        }
        lookForCalls()
        if let seconds = DevTools.noteSeconds { takeNote(for: seconds) }
    }

    /// `--take-note seconds`: what pressing the shortcut twice does, then quit. For machines that can't press keys.
    private func takeNote(for seconds: Double) {
        Task {
            recorder.toggle()
            try? await Task.sleep(for: .seconds(seconds))
            recorder.toggle()
            while recorder.isActive || !model.writing.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(5)) // long enough to look at the note
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ n: Notification) { Engine.shared.shutDown() }

    /// Offers to take notes once per call, for those who forget.
    private func lookForCalls() {
        Task { [weak self] in
            var rule = CallOffer()
            while true {
                try? await Task.sleep(for: .seconds(4))
                guard let self else { return }
                guard model.settings.offerOnCall, model.settings.didSetUp else { continue }
                let use = await Task.detached(priority: .utility) { CallApps.look() }.value
                switch rule.look(use, isTakingNotes: recorder.isActive) {
                case .offer(let app): showOffer(app.name)
                case .withdraw: closeOffer()
                case nil: break
                }
            }
        }
    }

    private func showOffer(_ app: String) {
        closeOffer()
        let p = FloatingPanel("Take notes?", OfferView(app: app, shortcut: model.settings.shortcut.display, take: { [weak self] in
            self?.closeOffer()
            if self?.recorder.state == .idle { self?.recorder.toggle() }
        }, dismiss: { [weak self] in self?.closeOffer() }))
        offer = p
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            if self?.offer === p { self?.closeOffer() }
        }
    }
    private func closeOffer() {
        offer?.orderOut(nil)
        offer = nil
    }

    /// The live transcript shows it too, but may be hidden.
    private func showCountdown(_ isStopping: Bool) {
        if !isStopping || panel?.isVisible == true {
            countdown?.orderOut(nil)
            countdown = nil
        } else if countdown == nil { countdown = FloatingPanel("Stopping soon", CountdownView(recorder: recorder)) }
    }

    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if model.settings.didSetUp { showLibrary() } else { showSetup() }
        return false
    }

    /// Quitting finishes the note first, however long the last words take. Whoever can't wait may quit anyway.
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.recorder.isActive else { return .terminateNow }
        model.showNote = { _ in }
        var isDone = false
        func quit() {
            guard !isDone else { return }
            isDone = true
            recorder.save() // nothing to do if the note is finished
            a.reply(toApplicationShouldTerminate: true)
        }
        Task {
            let asked = Date()
            var notice: NSPanel?
            if recorder.state == .starting { recorder.toggle() } else { Task { await recorder.stop() } }
            while recorder.isActive, !isDone {
                try? await Task.sleep(for: .milliseconds(100))
                let waited = Date().timeIntervalSince(asked)
                // Still downloading a model, perhaps: that isn't worth waiting for.
                if recorder.state == .starting, waited > 20 { break }
                if notice == nil, waited > 2, recorder.state == .finishing { notice = FloatingPanel("Finishing the note", FinishingView(quit: quit)) }
            }
            quit()
        }
        return .terminateLater
    }

    // MARK: Recording state

    private var last = Recorder.State.idle
    private func stateChanged(_ s: Recorder.State) {
        defer { last = s }
        updateIcon(s, recorder.elapsed)
        if s == .starting {
            if model.settings.showPanel { showPanel() }
            if model.settings.playSounds { NSSound(named: "Tink")?.play() }
        }
        if s == .finishing, model.settings.playSounds { NSSound(named: "Pop")?.play() }
        if s == .idle, last != .idle { panel?.orderOut(nil) }
    }

    private func updateIcon(_ s: Recorder.State, _ elapsed: Double) {
        guard let b = status?.button else { return }
        let on = s == .recording || s == .starting
        let deaf = on && recorder.cannotHearOthers
        let name = deaf ? "exclamationmark.circle.fill" : on ? "record.circle.fill" : s == .finishing ? "ellipsis.circle" : "waveform"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: deaf ? "Taking notes, but no sound from the others" : on ? "Taking notes" : "Local Note Taker")
        if on {
            b.image = image?.withSymbolConfiguration(.init(paletteColors: [.white, deaf ? .systemOrange : .systemRed]))
            b.title = " " + Transcript.clock(elapsed)
        } else {
            image?.isTemplate = true
            b.image = image
            // Halfway through the shortcut: show what's still to be pressed.
            b.title = isArmed ? " " + (model.settings.shortcut.labels.last ?? "") + "?" : ""
        }
    }

    private func showPanel() {
        if panel == nil {
            let p = LiveWindow(contentRect: NSRect(x: 0, y: 0, width: 370, height: 340),
                               styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            p.titleVisibility = .hidden
            p.titlebarAppearsTransparent = true
            for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { p.standardWindowButton(b)?.isHidden = true }
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.isMovableByWindowBackground = true
            p.title = "Live transcript"
            p.contentView = NSHostingView(rootView: LivePanel(model: model, recorder: recorder, settings: model.settings) { [weak self] in self?.hidePanel() })
            if !p.setFrameUsingName("LivePanel"), let s = NSScreen.main?.visibleFrame {
                p.setFrameOrigin(NSPoint(x: s.maxX - p.frame.width - 16, y: s.maxY - p.frame.height - 16))
            }
            p.setFrameAutosaveName("LivePanel")
            panel = p
        }
        panel?.orderFrontRegardless() // without taking the keyboard away from the call
        showCountdown(recorder.stoppingIn != nil)
    }
    private func hidePanel() {
        panel?.orderOut(nil)
        showCountdown(recorder.stoppingIn != nil)
    }

    // MARK: Windows

    private func show<V: View>(_ id: String, _ title: String, resizable: Bool = false, _ view: @autoclosure () -> V) {
        let w: NSWindow
        if let old = windows[id] { w = old } else {
            let host = NSHostingController(rootView: view())
            w = NSWindow(contentViewController: host)
            w.title = title
            w.styleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            if resizable { w.setContentSize(NSSize(width: 980, height: 680)); w.contentMinSize = NSSize(width: 680, height: 420) } else {
                // SwiftUI would only size the window once it shows, growing it off the screen after centering.
                host.view.layoutSubtreeIfNeeded()
                w.setContentSize(host.view.fittingSize)
            }
            w.center()
            if resizable { w.setFrameAutosaveName(id) }
            windows[id] = w
        }
        NSApp.setActivationPolicy(.regular) // so the window gets a Dock icon and ⌘Tab
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { w.makeFirstResponder(nil) } // don't start out editing the first text field
    }

    func windowWillClose(_ n: Notification) {
        guard let w = n.object as? NSWindow else { return }
        if let id = windows.first(where: { $0.value == w })?.key, id != "Library" { windows[id] = nil }
        if !windows.values.contains(where: { $0 != w && $0.isVisible }) { NSApp.setActivationPolicy(.accessory) }
    }

    @objc func showLibrary() {
        if model.page == nil { model.selection = model.notes.first?.id }
        show("Library", "Local Note Taker", resizable: true, LibraryView(model: model, recorder: recorder, settings: model.settings))
    }
    @objc private func showSettings() { show("Settings", "Settings", SettingsView(model: model, settings: model.settings)) }
    @objc private func showSetup() {
        show("Setup", "Local Note Taker", SetupView(model: model, settings: model.settings) { [weak self] in
            guard let self else { return }
            model.settings.didSetUp = true
            model.applyShortcut(model.settings.shortcut)
            windows["Setup"]?.close()
            showLibrary()
        })
        model.applyShortcut(model.settings.shortcut)
    }

    // MARK: Menus

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let active = recorder.isActive
        if active, recorder.cannotHearOthers { menu.addItem(.sectionHeader(title: "No sound from the others")) }
        let toggle = item(active ? "Stop and Save" : "Take Notes", #selector(toggleRecording))
        toggle.isEnabled = recorder.state != .finishing
        toggle.badge = NSMenuItemBadge(string: model.settings.shortcut.display)
        menu.addItem(toggle)
        if active { menu.addItem(item(panel?.isVisible == true ? "Hide Live Transcript" : "Show Live Transcript", #selector(showLive))) }
        menu.addItem(.separator())
        if !model.notes.isEmpty {
            menu.addItem(.sectionHeader(title: "Recent"))
            for n in model.notes.prefix(5) {
                let i = item(n.title, #selector(openNote(_:)))
                i.subtitle = n.startedAt.formatted(.relative(presentation: .named)) + " · " + Transcript.clock(n.duration)
                i.representedObject = n.id
                menu.addItem(i)
            }
        }
        menu.addItem(item("All Notes…", #selector(showLibrary)))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(showSettings), ","))
        menu.addItem(item("Quit", #selector(NSApplication.terminate(_:)), "q", target: NSApp))
        menu.autoenablesItems = false
    }

    private func item(_ title: String, _ action: Selector, _ key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = target ?? self
        return i
    }

    @objc private func toggleRecording() { recorder.toggle() }
    @objc private func showLive() { if panel?.isVisible == true { hidePanel() } else { showPanel() } }
    @objc private func openNote(_ i: NSMenuItem) {
        model.selection = i.representedObject as? UUID
        showLibrary()
    }

    /// Needed for ⌘C, ⌘V, ⌘W and friends to work in the app's windows.
    private func mainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: ""), sub = NSMenu(title: title)
            items.forEach(sub.addItem)
            top.submenu = sub
            main.addItem(top)
        }
        func std(_ t: String, _ s: String, _ k: String) -> NSMenuItem { NSMenuItem(title: t, action: Selector((s)), keyEquivalent: k) }
        add("Local Note Taker", [item("Settings…", #selector(showSettings), ","), .separator(), std("Hide Local Note Taker", "hide:", "h"),
                                 std("Quit Local Note Taker", "terminate:", "q")])
        add("Edit", [std("Undo", "undo:", "z"), std("Redo", "redo:", "Z"), .separator(), std("Cut", "cut:", "x"), std("Copy", "copy:", "c"),
                     std("Paste", "paste:", "v"), std("Select All", "selectAll:", "a")])
        add("Window", [std("Close", "performClose:", "w"), std("Minimize", "performMiniaturize:", "m"), item("All Notes", #selector(showLibrary), "0")])
        return main
    }
}
