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
    @Published var folder: Folder?
    let syncStore = SyncStore()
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
    private var schedule = SyncSchedule()
    private var lastMaintenance = ProcessInfo.processInfo.systemUptime
    private var queued: SyncDirection = []
    private var session = UUID()
    var lastActivity = Date()

    init(board: UIPasteboard, store: Archive? = nil) {
        self.board = board
        self.count = board.changeCount
        self.store = store
        if store == nil {
            do { folder = try syncStore.load().folder }
            catch { issue = error.localizedDescription }
        }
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
        guard !locked else { return }
        await refresh(started ? schedule.poll() : schedule.start())
    }

    func syncNow() async { await refresh(schedule.manual()) }

    func pollSync() async {
        guard !locked, !busy else { return }
        let due = schedule.poll()
        if !due.isEmpty || ProcessInfo.processInfo.systemUptime - lastMaintenance >= 30 { await refresh(due) }
    }

    private func refresh(_ direction: SyncDirection) async {
        guard !locked else { return }
        queued.formUnion(direction)
        guard !busy else { return }
        busy = true
        defer { busy = false }
        repeat {
            let next = queued
            queued = []
            await syncOnce(next)
        } while !queued.isEmpty && !locked && folder != nil && !Task.isCancelled
    }

    private func syncOnce(_ direction: SyncDirection) async {
        do {
            if !started {
                if let store {
                    apply(try await vault.initialize(store, days: days))
                } else {
                    apply(try await vault.start(days: days))
                }
                started = true
            } else {
                await vault.cleanPasteCache()
                let count = rows.count
                apply(try await vault.prune(days))
                if rows.count < count && !direction.contains(.upload) { requestUpload() }
            }
            lastMaintenance = ProcessInfo.processInfo.systemUptime
            guard let folder, !direction.isEmpty else { return }
            guard let key = try syncStore.savedKey() else { throw StorageError.missingKey }
            status = tr(.syncing)
            let snapshot = try await folder.synchronize(vault: vault, key: key, days: days,
                                                       limitMB: UserDefaults.standard.integer(forKey: "syncLimitMB"), direction: direction)
            apply(snapshot)
            if snapshot.pendingRemovals { schedule.retryUpload() }
            status = tr(.synced, Date().formatted(date: .omitted, time: .standard))
        } catch {
            if direction.contains(.upload) { schedule.retryUpload() }
            if started { status = error.localizedDescription }
            else { issue = error.localizedDescription }
        }
    }

    func connect(_ url: URL, provider: String, joining: Bool, key: Data) async {
        guard !locked, folder == nil, !busy else { return }
        guard url.startAccessingSecurityScopedResource() else { issue = tr(.folderError); return }
        defer { url.stopAccessingSecurityScopedResource() }
        busy = true
        do {
            let config = try Folder(provider: provider, url: url)
            folder = try await syncStore.connect(config, key: key, joining: joining, allowed: { !locked }) {
                try await vault.prepare(config, key: key, joining: joining)
            }
        } catch { issue = error.localizedDescription }
        busy = false
        if folder != nil { await refresh(schedule.start()) }
    }

    func connect(_ server: ServerProfile, key: Data, joining: Bool) async throws {
        guard !locked, folder == nil, !busy else { throw CancellationError() }
        do {
            busy = true
            defer { busy = false }
            folder = try await syncStore.connect(server: server, key: key, joining: joining, allowed: { !locked })
        }
        await refresh(schedule.start())
    }

    func disconnect() {
        guard !busy else { return }
        let credential: String?
        do { credential = try syncStore.disconnect() }
        catch { issue = error.localizedDescription; return }
        if let credential {
            do { try Keys.forget(credential) } catch { issue = error.localizedDescription }
        }
        folder = nil
        queued = []
        status = ""
    }

    func remove(_ ids: Set<UUID>) async {
        guard !locked else { return }
        do {
            apply(try await vault.delete(ids))
            requestUpload()
        }
        catch { issue = error.localizedDescription }
    }

    func copy(_ id: UUID, plain: Bool) async -> Bool {
        guard !locked else { return false }
        do {
            let clip = try await vault.forPaste(id)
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
           let key = try? syncStore.savedKey(), text == key.base64EncodedString() { return }
        let clip = Clip(source: UIDevice.current.model, kind: file ? .file : image ? .image : Kind.classify(text),
                        text: text, items: records)
        do {
            let result = try await vault.capture(clip, files: [], limitMB: UserDefaults.standard.integer(forKey: "syncLimitMB"),
                                                 syncFiles: folder != nil)
            apply(result.snapshot)
            if result.syncable { requestUpload() }
        }
        catch { issue = error.localizedDescription }
    }

    private func requestUpload() {
        guard folder != nil, !locked else { return }
        let direction = schedule.changed()
        if !direction.isEmpty { Task { await refresh(direction) } }
    }
}
