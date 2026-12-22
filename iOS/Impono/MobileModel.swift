import SwiftUI
import LocalAuthentication
import UniformTypeIdentifiers

@MainActor
final class MobileModel: ObservableObject {
    let vault = Vault()
    @Published var rows: [Summary] = []
    @Published var issue: String?
    @Published var status = ""
    @Published var busy = false
    @Published var locked = UserDefaults.standard.bool(forKey: "lock")
    @Published var folder = UserDefaults.standard.data(forKey: "folder").flatMap { try? JSONDecoder().decode(Folder.self, from: $0) }
    @Published var settings = false
    @AppStorage("days") var days = 30
    @AppStorage("lock") var protection = false
    @AppStorage("monitor") var monitor = false
    @AppStorage("previews") var automatic = false
    @AppStorage("displayLanguage") var language = ""
    @AppStorage("saveKey") var saveKey = "v"
    @AppStorage("useTab") var useTab = false
    @AppStorage("useOption") var useOption = false
    private var revision = 0
    private let board: UIPasteboard
    private var count: Int
    private let store: Archive?
    private var started = false
    private var session = UUID()
    var lastActivity = Date()

    init(board: UIPasteboard, store: Archive? = nil) {
        self.board = board
        self.count = board.changeCount
        self.store = store
    }

    func authenticate(enable: Bool? = nil) async {
        let context = LAContext()
        let token = session
        do {
            let reason: Message = enable == nil ? .unlockReason : (enable == true ? .protect : .unprotect)
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: tr(reason)),
                  token == session else { return }
            if let enable { protection = enable }
            locked = false
            lastActivity = Date()
            await refresh()
        } catch { issue = error.localizedDescription }
    }

    func secure() {
        session = UUID()
        settings = false
        if protection {
            locked = true
            rows = []
        }
    }

    func apply(_ value: Vault.Snapshot) {
        guard !locked, value.revision >= revision else { return }
        rows = value.rows
        revision = value.revision
    }

    func refresh() async {
        guard !locked, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if !started {
                if let store {
                    apply(try await vault.initialize(store, days: days))
                } else {
                    apply(try await vault.start(days: days))
                }
                started = true
            } else {
                apply(try await vault.prune(days))
            }
            guard let folder else { return }
            guard let key = try Keys.read("Sync") else { throw StorageError.missingKey }
            status = tr(.syncing)
            apply(try await folder.synchronize(vault: vault, key: key, days: days))
            status = tr(.synced, Date().formatted(date: .omitted, time: .standard))
        } catch {
            if started { status = error.localizedDescription }
            else { issue = error.localizedDescription }
        }
    }

    func connect(_ url: URL, provider: String, joining: Bool, input: String) async {
        guard !locked, folder == nil, !busy else { return }
        guard url.startAccessingSecurityScopedResource() else { issue = tr(.folderError); return }
        defer { url.stopAccessingSecurityScopedResource() }
        busy = true
        do {
            guard let key = joining ? Data(base64Encoded: input.trimmingCharacters(in: .whitespacesAndNewlines)) : Keys.random(),
                  key.count == 32 else { throw StorageError.wrongKey }
            let config = try Folder(provider: provider, url: url)
            try await vault.prepare(config, key: key, joining: joining)
            if !locked {
                try Keys.save(key, as: "Sync")
                UserDefaults.standard.set(try JSONEncoder().encode(config), forKey: "folder")
                folder = config
            }
        } catch { issue = error.localizedDescription }
        busy = false
        if folder != nil { await refresh() }
    }

    func connect(_ server: ServerProfile, key: Data, joining: Bool) async {
        guard !locked, folder == nil, !busy else { return }
        busy = true
        do { folder = try await server.configure(key: key, joining: joining) }
        catch { issue = error.localizedDescription }
        busy = false
        if folder != nil { await refresh() }
    }

    func disconnect() {
        guard !busy else { return }
        if let credential = folder?.credential {
            do { try Keys.forget(credential) } catch { issue = error.localizedDescription }
        }
        folder = nil
        status = ""
        UserDefaults.standard.removeObject(forKey: "folder")
    }

    func remove(_ ids: Set<UUID>) async {
        guard !locked else { return }
        do { apply(try await vault.delete(ids)) }
        catch { issue = error.localizedDescription }
    }

    func copy(_ id: UUID, plain: Bool) async -> Bool {
        guard !locked else { return false }
        do {
            let clip = try await vault.fetch(id)
            guard !locked, UIApplication.shared.applicationState == .active else { return false }
            let items = clip.representations(plain: plain).map { $0 as [String: Any] }
            board.setItems(items, options: [:])
            count = board.changeCount
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return true
        } catch { issue = error.localizedDescription; return false }
    }

    func capture(automatic: Bool = false) async {
        guard !locked, started, UIApplication.shared.applicationState == .active else { return }
        if automatic && (!monitor || count == board.changeCount) { return }
        count = board.changeCount
        let version = count
        let items = board.items
        if automatic && items.isEmpty { return }
        guard !items.isEmpty else { if !automatic { issue = tr(.unavailable) }; return }
        let types = items.flatMap { $0.keys }
        guard !Privacy.excludes(types, source: items.first?["org.nspasteboard.source"] as? String) else {
            if !automatic { issue = tr(.sensitive) }
            return
        }
        var records = [[String: Data]]()
        var strings = [String]()
        var size = 0
        var image = false, file = false
        for item in items {
            var record = [String: Data]()
            for (type, value) in item {
                if let string = value as? String, let uti = UTType(type), uti.conforms(to: .text) || uti.conforms(to: .url) {
                    record[type] = Data(string.utf8)
                    if uti.conforms(to: .plainText) || type == "public.text" { record[UTType.utf8PlainText.identifier] = Data(string.utf8) }
                } else if let url = value as? URL {
                    record[url.isFileURL ? "public.file-url" : "public.url"] = Data(url.absoluteString.utf8)
                } else if let picture = value as? UIImage {
                    record["public.png"] = picture.pngData()
                } else if let data = value as? Data, let uti = UTType(type) {
                    if uti.conforms(to: .image) && !["public.png","public.jpeg","public.tiff","com.compuserve.gif"].contains(type) {
                        record["public.png"] = UIImage(data: data)?.pngData()
                    } else if uti.conforms(to: .text) || uti.conforms(to: .image) || uti.conforms(to: .url) || uti == .pdf {
                        record[type] = data
                    }
                }
            }
            guard !record.isEmpty else { issue = tr(.unavailable); return }
            size += record.values.reduce(0) { $0 + $1.count }
            guard size <= 48 * 1024 * 1024 else { issue = tr(.tooBig); return }
            records.append(record)
            if let data = record["public.utf8-plain-text"] ?? record["public.url"] ?? record["public.file-url"] {
                strings.append(String(decoding: data, as: UTF8.self))
            } else if let data = record["public.rtf"], let string = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
                strings.append(string.string)
            }
            image = image || record.keys.contains { UTType($0)?.conforms(to: .image) == true }
            file = file || record["public.file-url"] != nil || record["com.adobe.pdf"] != nil
        }
        guard version == board.changeCount, !locked else { return }
        let text = strings.joined(separator: "\n")
        if automatic, image == false, file == false, !text.isEmpty,
           let key = try? Keys.read("Sync"), text == key.base64EncodedString() { return }
        let clip = Clip(source: UIDevice.current.model, kind: file ? .file : image ? .image : Kind.classify(text),
                        text: text, items: records)
        do { apply(try await vault.insert(clip)) }
        catch { issue = error.localizedDescription }
    }
}
