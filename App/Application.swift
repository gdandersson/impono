import SwiftUI
import Carbon.HIToolbox
#if SWIFT_PACKAGE
import ImponoCore
#endif

@main
@MainActor
enum ImponoApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = Application()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class Shelf: NSPanel {
    override var canBecomeKey: Bool { true }
    var key: (NSEvent) -> Bool = { _ in false }
    var lostFocus: () -> Void = {}

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && key(event) { return }
        super.sendEvent(event)
    }

    override func resignKey() {
        super.resignKey()
        if isVisible { lostFocus() }
    }
}

@MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = Model()
    private var status: NSStatusItem!
    private var spinner: Timer?
    private var spinnerFrame = 0
    private(set) var panel: Shelf?
    private var settings: NSWindow?
    private var welcome: NSWindow?
    private var toast: NSPanel?
    private var destination: NSRunningApplication?
    private var lastExternalApp: NSRunningApplication?
    private var pasting = false
    private var idle: Timer?
    private var monitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A sandboxed relaunch briefly has two processes. Let the previous
        // one release its global hotkey and vault before starting capture.
        if let identifier = Bundle.main.bundleIdentifier,
           let previous = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .first(where: { $0 != .current && $0.isFinishedLaunching && $0.bundleURL == Bundle.main.bundleURL }) {
            Task {
                for _ in 0..<100 where !previous.isTerminated {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard previous.isTerminated else { NSApp.terminate(nil); return }
                start()
            }
        } else {
            start()
        }
    }

    func installStatusItem(_ item: NSStatusItem) {
        status = item
        status.button?.target = self
        status.button?.action = #selector(statusClick(_:))
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateIcon()
        model.stateChanged = { [weak self] in self?.updateIcon() }
        model.syncActivity = { [weak self] active in self?.showSyncActivity(active) }
    }

    private func start() {
        installEditMenu()
        installStatusItem(NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength))
        model.languageChanged = { [weak self] in
            self?.installEditMenu()
            self?.settings?.title = "Impono · " + tr(.settings)
            self?.updateIcon()
        }
        model.hotKey.onPress = { [weak self] in self?.toggle() }
        model.closeWindows = { [weak self] in self?.closeAll() }
        model.dismiss = { [weak self] in self?.dismiss() }
        model.openSettings = { [weak self] in self?.preferences() }
        model.paste = { [weak self] plain in self?.paste(plain) }
        let center = NSWorkspace.shared.notificationCenter
        rememberFrontmostApp()
        center.addObserver(self, selector: #selector(rememberFrontmostApp),
                           name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for event in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(lock), name: event, object: nil)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .scrollWheel]) { [weak self] event in
            self?.resetIdle()
            return event
        }
        if model.consent {
            model.start()
            if CommandLine.arguments.contains("--recover-sftp") {
                showPreferences(recoverSFTP: true)
            }
        } else { onboard() }
    }

    private func resetIdle() {
        idle?.invalidate()
        guard model.lockEnabled, !model.locked else { return }
        idle = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.lock() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { toggle() }
        return true
    }

    private func installEditMenu() {
        let bar = NSMenu()
        let main = NSMenu()
        main.addItem(withTitle: tr(.quit), action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        bar.addItem(withTitle: "Impono", action: nil, keyEquivalent: "").submenu = main
        let edit = NSMenu(title: tr(.edit))
        for (name, action, key) in [(tr(.cut), #selector(NSText.cut(_:)), "x"),
                                    (tr(.copy), #selector(NSText.copy(_:)), "c"),
                                    (tr(.paste), #selector(NSText.paste(_:)), "v"),
                                    (tr(.selectAll), #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(withTitle: name, action: action, keyEquivalent: key)
        }
        bar.addItem(withTitle: tr(.edit), action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = bar
    }

    private func showSyncActivity(_ active: Bool) {
        guard active else {
            guard let spinner else { return }
            spinner.invalidate()
            self.spinner = nil
            updateIcon()
            return
        }
        guard spinner == nil else { return }
        spinnerFrame = 0
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.spinnerFrame = (self.spinnerFrame + 1) % 12
                self.updateIcon()
            }
        }
        spinner = timer
        updateIcon()
        RunLoop.main.add(timer, forMode: .common)
    }

    func updateIcon() {
        let title = "Impono · " + tr(spinner != nil ? .syncing : model.recording ? .recording : .inactive)
        status.button?.image = Brand.menuIcon(recording: model.recording, title: title,
                                              frame: spinner == nil ? nil : spinnerFrame)
        let action: Message = !model.consent ? .setupApp : (model.locked ? .unlock : .show)
        let hint = model.issue == nil ? title : tr(.issue)
        status.button?.toolTip = tr(action) + "  " + model.shortcut(.history).label + "\n" + hint
    }

    static func opensMenu(_ type: NSEvent.EventType?, modifiers: NSEvent.ModifierFlags) -> Bool {
        type == .rightMouseUp || modifiers.contains(.control)
    }

    @objc private func statusClick(_ button: NSStatusBarButton) {
        let event = NSApp.currentEvent
        guard Self.opensMenu(event?.type, modifiers: event?.modifierFlags ?? []) else {
            toggle()
            return
        }
        let menu = statusMenu()
        let below = button.isFlipped ? button.bounds.maxY + 3 : button.bounds.minY - 3
        menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: below), in: button)
    }

    func statusMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ selector: Selector?) {
            menu.addItem(withTitle: title, action: selector, keyEquivalent: "").target = self
        }
        if model.consent {
            add(tr(model.locked ? .unlock : .show) + "    " + model.shortcut(.history).label, #selector(showHistory))
            if model.lockEnabled && !model.locked { add(tr(.lock), #selector(lock)) }
            if !model.paused || !model.locked {
                add(tr(model.paused ? .resume : .pause), #selector(pause))
            }
            if model.folder != nil { add(tr(.syncNow), #selector(syncNow)) }
            if model.issue != nil { add(tr(.issue), nil) }
            menu.addItem(.separator())
            add(tr(.settings) + "…", #selector(preferences))
        } else {
            add(tr(.setupApp), #selector(onboard))
        }
        menu.addItem(.separator())
        add(tr(.quit), #selector(quit))
        return menu
    }

    @objc private func showHistory() {
        if let panel { panel.makeKeyAndOrderFront(nil) } else { toggle() }
    }

    @objc private func syncNow() { model.syncNow() }

    @objc private func pause() {
        guard !model.locked || !model.paused else { return }
        model.toggleCapture()
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc func lock() { model.lock() }

    @objc private func rememberFrontmostApp() {
        guard let app = NSWorkspace.shared.frontmostApplication, app != .current else { return }
        lastExternalApp = app
    }

    @objc func toggle() {
        guard model.consent else { onboard(); return }
        if panel != nil { dismiss(); return }
        if settings != nil { settings?.close() }
        rememberFrontmostApp()
        destination = lastExternalApp
        model.unlock { [weak self] in self?.present() }
    }

    private var screen: NSRect {
        guard let display = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main else { return .zero }
        // Keep the shelf above a bottom Dock without sacrificing width to a side Dock.
        return NSRect(x: display.frame.minX, y: display.visibleFrame.minY,
                      width: display.frame.width, height: display.visibleFrame.height)
    }

    private func present() {
        guard !model.locked else { return }
        model.browse()
        let window = makePanel(in: screen)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window)
        resetIdle()
    }

    func makePanel(in rect: NSRect) -> Shelf {
        let width = rect.width
        let frame = NSRect(x: rect.minX, y: rect.minY, width: width, height: 324)
        let window = Shelf(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.level = .popUpMenu
        window.hasShadow = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.key = { [weak self] in self?.handle($0) ?? false }
        window.lostFocus = { [weak self] in self?.dismiss() }
        window.contentView = NSHostingView(rootView: Overlay(model: model).frame(width: width, height: 324))
        panel = window
        return window
    }

    func handle(_ event: NSEvent) -> Bool {
        guard !model.locked else { return true }
        let editing = panel?.firstResponder as? NSTextView
        if editing?.hasMarkedText() == true { return false }
        if model.shortcut(.paste).matches(event) { model.paste(false); return true }
        if model.shortcut(.plain).matches(event) { model.paste(true); return true }
        switch Int(event.keyCode) {
        case kVK_Escape:
            if model.searching || editing != nil {
                model.searching = false
                panel?.makeFirstResponder(panel)
            } else { dismiss() }
            return true
        case kVK_LeftArrow, kVK_RightArrow:
            guard !model.searching && editing == nil else { return false }
            let rtl = Message.rightToLeft
            let towardStart = (Int(event.keyCode) == kVK_LeftArrow) != rtl
            model.selected = History.step(model.selected, by: towardStart ? -1 : 1, in: model.filtered)
            return true
        case kVK_Delete where editing == nil && !model.searching:
            if let id = model.selected { model.remove([id]) }
            return true
        default:
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "f" {
                model.searching = true
                return true
            }
            guard editing == nil, event.modifierFlags.intersection([.command, .control, .function]).isEmpty,
                  let text = event.characters, !text.isEmpty, !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { return false }
            model.query += text
            model.searching = true
            return true
        }
    }

    private func dismiss(relock: Bool = true) {
        let window = panel
        panel = nil
        window?.lostFocus = {}
        window?.orderOut(nil)
        window?.contentView = nil
        model.browse()
        if relock && settings == nil && !model.locked { model.lock() }
    }

    private func closeAll() {
        dismiss(relock: false)
        settings?.attachedSheet?.orderOut(nil)
        settings?.close()
        settings = nil
        idle?.invalidate()
    }

    private func paste(_ plain: Bool) {
        guard !pasting, let id = model.selected, let current = panel, !model.locked else { return }
        pasting = true
        let target = destination
        Task {
            defer { pasting = false }
            do {
                let clip = try await model.vault.forPaste(id)
                guard current === panel, !model.locked, model.selected == id else { return }
                guard let version = model.write(clip, plain: plain) else { NSSound.beep(); return }
                dismiss()
                let result = await Clipboard.sendPaste(to: target, version: version) {
                    self.panel == nil && self.settings == nil
                }
                guard NSPasteboard.general.changeCount == version else { return }
                switch result {
                case .sent, .cancelled: break
                case .needsAccess: explainPasteAccess()
                case .targetUnavailable: notify(tr(.copied))
                }
            } catch { model.report(error) }
        }
    }

    private func explainPasteAccess() {
        let alert = NSAlert()
        alert.messageText = tr(.pasteDenied)
        alert.informativeText = tr(.pasteInfo) + "\n\n" + tr(.relaunchHint)
        alert.addButton(withTitle: tr(.request))
        alert.addButton(withTitle: tr(.relaunch))
        alert.addButton(withTitle: tr(.dismiss)).keyEquivalent = "\u{1b}"
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            CGRequestPostEventAccess()
        case .alertSecondButtonReturn:
            Self.relaunch()
        default: break
        }
        // Never replay a pending paste after the user leaves to grant permission.
    }

    // macOS may cache a denied PostEvent check for the lifetime of the process.
    static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        Task {
            do {
                let replacement = try await NSWorkspace.shared.openApplication(
                    at: Bundle.main.bundleURL, configuration: configuration)
                guard replacement != .current, !replacement.isTerminated else { NSSound.beep(); return }
                NSApp.terminate(nil)
            } catch {
                NSApp.presentError(error)
            }
        }
    }

    private func notify(_ message: String) {
        toast?.orderOut(nil)
        let window = NSPanel(contentRect: NSRect(x: screen.midX - 195, y: screen.minY + 36, width: 390, height: 44),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: Text(message).font(.headline).foregroundStyle(.primary)
            .frame(width: 390, height: 44).background(.regularMaterial, in: Capsule()))
        window.backgroundColor = .clear
        window.isOpaque = false
        window.ignoresMouseEvents = true
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hidesOnDeactivate = false
        toast = window
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { window.orderOut(nil) }
    }

    private func show(_ window: NSWindow) {
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc func onboard() {
        if let welcome { show(welcome); return }
        let window = NSWindow(contentViewController: NSHostingController(rootView: Welcome(model: model) { [weak self] in
            self?.model.allow()
            self?.welcome?.close()
        }))
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        welcome = window
        show(window)
    }

    @objc func preferences() {
        showPreferences(recoverSFTP: false)
    }

    private func showPreferences(recoverSFTP: Bool) {
        dismiss(relock: false)
        model.unlock { [weak self] in
            guard let self else { return }
            if let settings { show(settings); return }
            let view = Preferences(model: model, tab: recoverSFTP ? .sync : .general, recoverSFTP: recoverSFTP)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.styleMask = [.titled, .closable]
            window.title = "Impono · " + tr(.settings)
            settings = window
            show(window)
            resetIdle()
        }
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === settings {
            settings = nil
            if !model.locked { model.lock() }
        } else { welcome = nil }
    }
}
