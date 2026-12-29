import AppKit
import Carbon.HIToolbox
#if SWIFT_PACKAGE
import ImponoCore
#endif

@MainActor
enum Clipboard {
    static let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")
    static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .init("public.jpeg"), .tiff, .init("com.compuserve.gif")]
    static let supported: [NSPasteboard.PasteboardType] = [
        .string, .rtf, .rtfd, .html, .init("public.url"), .fileURL, .pdf, .color, .init("public.url-name")
    ] + imageTypes

    static func capture(_ board: NSPasteboard, app: NSRunningApplication?) throws -> Clip? {
        let version = board.changeCount
        guard let items = board.pasteboardItems, !items.isEmpty else { return nil }
        let types = items.flatMap { $0.types.map(\.rawValue) }
        guard !Privacy.excludes(types, source: app?.bundleIdentifier) else { return nil }
        let claimed = items.first?.string(forType: sourceType)
        let bundleID = claimed?.isEmpty == false ? claimed : app?.bundleIdentifier
        guard !Privacy.excludes(types, source: bundleID) else { return nil }
        var records: [[String: Data]] = []
        var texts: [String] = []
        var size = 0
        for item in items {
            var record: [String: Data] = [:]
            // Finder can also offer an expensive image representation. A file
            // selection needs its URLs only, regardless of the file size.
            let formats: [NSPasteboard.PasteboardType] = item.types.contains(.fileURL) && app?.bundleIdentifier == "com.apple.finder"
                ? [.fileURL] : supported
            for type in formats where item.types.contains(type) {
                if imageTypes.contains(type), imageTypes.contains(where: { record[$0.rawValue] != nil }) { continue }
                guard let data = item.data(forType: type) else { continue }
                size += data.count
                guard size <= 48 * 1024 * 1024 else { throw CaptureError.tooLarge }
                record[type.rawValue] = data
            }
            guard !record.isEmpty else { return nil }
            records.append(record)
            if let text = item.string(forType: .string) ?? item.string(forType: .init("public.url")) ?? item.string(forType: .fileURL) {
                texts.append(text)
            } else if let data = record[NSPasteboard.PasteboardType.rtf.rawValue],
                      let rich = NSAttributedString(rtf: data, documentAttributes: nil) {
                texts.append(rich.string)
            } else if let data = record[NSPasteboard.PasteboardType.rtfd.rawValue],
                      let rich = NSAttributedString(rtfd: data, documentAttributes: nil) {
                texts.append(rich.string)
            } else if let data = record[NSPasteboard.PasteboardType.html.rawValue],
                      let html = try? XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]) {
                // Parse locally. Rendering untrusted HTML could request remote subresources.
                let nodes = try html.nodes(forXPath: "//body//text()[not(ancestor::style or ancestor::script)]")
                texts.append(nodes.compactMap(\.stringValue).joined(separator: " "))
            }
        }
        guard version == board.changeCount else { return nil }
        let text = texts.joined(separator: "\n")
        let kind: Kind
        if types.contains(NSPasteboard.PasteboardType.fileURL.rawValue) { kind = .file }
        else if imageTypes.contains(where: { types.contains($0.rawValue) }) { kind = .image }
        else if types.contains(NSPasteboard.PasteboardType.pdf.rawValue) { kind = .file }
        else { kind = Kind.classify(text) }
        let name = bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { $0.deletingPathExtension().lastPathComponent } ?? app?.localizedName ?? bundleID ?? tr(.unknown)
        return Clip(source: name, bundleID: bundleID, kind: kind, text: text, items: records)
    }

    static func write(_ clip: Clip, plain: Bool, to board: NSPasteboard) -> Bool {
        if clip.kind == .file, !clip.items.isEmpty {
            let urls = clip.items.compactMap { record -> NSURL? in
                guard let bytes = record[NSPasteboard.PasteboardType.fileURL.rawValue],
                      let url = URL(dataRepresentation: bytes, relativeTo: nil), url.isFileURL else { return nil }
                return url as NSURL
            }
            if urls.count == clip.items.count {
                board.clearContents()
                return board.writeObjects(urls)
            }
        }
        let items = clip.representations(plain: plain).map { record in
            let item = NSPasteboardItem()
            for (type, data) in record { item.setData(data, forType: .init(type)) }
            return item
        }
        board.clearContents()
        return board.writeObjects(items)
    }

    static func pasteEvents() -> (CGEvent, CGEvent)? {
        let source = CGEventSource(stateID: .privateState)
        let v = CGKeyCode(kVK_ANSI_V)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false) else { return nil }
        // Never carry Shift (plain paste) or the overlay shortcut into the destination.
        down.flags = .maskCommand
        up.flags = .maskCommand
        return (down, up)
    }

    enum PasteResult: Equatable {
        case sent, needsAccess, targetUnavailable, cancelled
    }

    static func sendPaste(to target: NSRunningApplication?, version: Int,
                          hasAccess: () -> Bool = CGPreflightPostEventAccess,
                          stillDismissed: () -> Bool) async -> PasteResult {
        guard hasAccess() else { return .needsAccess }
        guard let target, target != .current, !target.isTerminated else { return .targetUnavailable }
        let workspace = NSWorkspace.shared
        if workspace.frontmostApplication == .current {
            NSApp.yieldActivation(to: target)
            target.activate(options: [])
        }
        // Give the nonactivating panel time to return keyboard focus to the editor.
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled, stillDismissed(),
                  NSPasteboard.general.changeCount == version else { return .cancelled }
            guard !target.isTerminated else { return .targetUnavailable }
            guard let front = workspace.frontmostApplication, front != .current else { continue }
            guard front == target else { return .targetUnavailable }
            guard target.isActive else { continue }
            guard let (down, up) = pasteEvents() else { return .targetUnavailable }
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            return .sent
        }
        return .targetUnavailable
    }

    enum CaptureError: LocalizedError {
        case tooLarge
        var errorDescription: String? { tr(.tooBig) }
    }
}

enum Action: String, CaseIterable {
    case history = "Show history", paste = "Paste", plain = "Paste as plain text"

    var title: String {
        switch self {
        case .history: tr(.show)
        case .paste: tr(.paste)
        case .plain: tr(.plainPaste)
        }
    }

    var initial: Shortcut {
        switch self {
        case .history: return Shortcut(kVK_ANSI_V, [.command, .shift])
        case .paste: return Shortcut(kVK_Return, [])
        case .plain: return Shortcut(kVK_Return, .shift)
        }
    }
}

struct Shortcut: Codable, Equatable {
    let code: UInt16
    let flags: UInt
    var modifiers: NSEvent.ModifierFlags { .init(rawValue: flags) }
    init(_ key: Int, _ mask: NSEvent.ModifierFlags) {
        code = UInt16(key)
        flags = mask.intersection([.command, .shift, .control, .option]).rawValue
    }

    init(_ event: NSEvent) { self.init(Int(event.keyCode), event.modifierFlags) }

    var symbol: String {
        switch Int(code) {
        case kVK_Return, kVK_ANSI_KeypadEnter: return "↩"
        case kVK_Space: return "␣"
        case kVK_Tab: return "⇥"
        default:
            let map = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",
                       12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",
                       22:"6",23:"5",25:"9",26:"7",28:"8",29:"0",31:"O",32:"U",34:"I",35:"P",
                       37:"L",38:"J",40:"K",45:"N",46:"M"]
            return map[Int(code)] ?? ""
        }
    }

    var label: String {
        (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "")
        + (modifiers.contains(.shift) ? "⇧" : "") + (modifiers.contains(.command) ? "⌘" : "") + symbol
    }

    func valid(for action: Action) -> Bool {
        guard !symbol.isEmpty, !["⌘C", "⌘V", "⌘X", "⌘A", "⌘Z", "⌘Q", "⌘F"].contains(label) else { return false }
        if action != .history && ["↩", "⇥"].contains(symbol) { return true }
        return !modifiers.intersection([.command, .control, .option]).isEmpty
    }

    func matches(_ event: NSEvent) -> Bool {
        let other = Shortcut(event)
        return self == other || (symbol == "↩" && other.symbol == symbol && flags == other.flags)
    }
}

final class HotKey {
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onPress: () -> Void = {}

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            guard let context, GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                id.signature == 0x494D504F else { return OSStatus(eventNotHandledErr) }
            Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue().onPress()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func register(_ shortcut: Shortcut) -> Bool {
        let mask = shortcut.modifiers
        var flags: UInt32 = 0
        if mask.contains(.command) { flags |= UInt32(cmdKey) }
        if mask.contains(.shift) { flags |= UInt32(shiftKey) }
        if mask.contains(.control) { flags |= UInt32(controlKey) }
        if mask.contains(.option) { flags |= UInt32(optionKey) }
        var next: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(shortcut.code), flags,
            EventHotKeyID(signature: 0x494D504F, id: UInt32(shortcut.code) | (flags << 16)),
            GetApplicationEventTarget(), 0, &next)
        guard status == noErr else { return false }
        if let reference { UnregisterEventHotKey(reference) }
        reference = next
        return true
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}
