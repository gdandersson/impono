import SwiftUI
import LocalAuthentication
import ServiceManagement
#if SWIFT_PACKAGE
import ImponoCore
#endif

@MainActor
final class Model: ObservableObject {
    let vault = Vault()
    let hotKey = HotKey()
    private let defaults = UserDefaults.standard
    private var revision = 0
    private var version = NSPasteboard.general.changeCount
    private var auth: LAContext?
    private var timer: Timer?
    private var maintenance: Timer?
    private var syncTask: Task<Void, Never>?
    private var schedule: SyncSchedule
    private var syncAgain: SyncDirection = []
    private var pendingWrites = 0
    private var syncID: UUID?
    var syncActivity: (Bool) -> Void = { _ in }
    @Published private(set) var preparing = false
    private var syncKey: Data?
    let syncStore: SyncStore
    var stateChanged: () -> Void = {}
    var languageChanged: () -> Void = {}
    @Published var language = AppLanguage.selection {
        didSet {
            if language.isEmpty {
                defaults.removeObject(forKey: AppLanguage.preferenceKey)
            } else {
                defaults.set(language, forKey: AppLanguage.preferenceKey)
            }
            languageChanged()
        }
    }
    var closeWindows: () -> Void = {}
    var openSettings: () -> Void = {}
    var paste: (Bool) -> Void = { _ in }
    var dismiss: () -> Void = {}
    @Published private(set) var rows: [Summary] = []
    @Published var filtered: [Summary] = []
    @Published var selected: UUID?
    @Published var query = "" { didSet { filterRows(reset: true) } }
    private var selectedFilter: Kind?
    @Published private(set) var filter: Kind?
    @Published var searching = false
    @Published var ready = false
    @Published var issue: String?
    @Published var shortcuts: [Action: Shortcut] = [:]
    @Published var login = SMAppService.mainApp.status == .enabled
    @Published var lockEnabled = UserDefaults.standard.bool(forKey: "lock")
    @Published var locked = UserDefaults.standard.bool(forKey: "lock")
    @Published var consent = UserDefaults.standard.bool(forKey: "consent")
    @Published var paused = UserDefaults.standard.bool(forKey: "paused")
    @Published var previews = UserDefaults.standard.bool(forKey: "previews") {
        didSet { defaults.set(previews, forKey: "previews") }
    }
    @Published var days = UserDefaults.standard.integer(forKey: "days") {
        didSet {
            defaults.set(days, forKey: "days")
            maintain()
        }
    }
    @Published var folder: Folder?
    @Published var syncStatus = ""
    var recording: Bool { consent && !paused && ready }
    var displayedKey: String { locked ? "" : syncKey?.base64EncodedString() ?? "" }

    init(store: SyncStore? = nil) {
        syncStore = store ?? SyncStore()
        schedule = SyncSchedule(defaults: syncStore.defaults)
        if days < 1 { days = 30 }
        for action in Action.allCases {
            shortcuts[action] = defaults.data(forKey: action.rawValue).flatMap {
                try? JSONDecoder().decode(Shortcut.self, from: $0)
            } ?? action.initial
        }
        do { folder = try syncStore.load().folder }
        catch { issue = error.localizedDescription }
    }

    func start() {
        guard consent else { return }
        if !hotKey.register(shortcut(.history)) { issue = tr(.busy) }
        Task {
            do {
                apply(try await vault.start(days: days))
                ready = true
                version = NSPasteboard.general.changeCount
                stateChanged()
                if folder != nil {
                    syncKey = try syncStore.savedKey()
                    sync(schedule.start())
                }
            } catch { report(error) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkPasteboard()
                self?.pollSync()
            }
        }
        timer?.tolerance = 0.08
        maintenance = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.maintain() }
        }
        maintenance?.tolerance = 3
    }

    func maintain() {
        guard ready else { return }
        Task { await vault.cleanPasteCache() }
        if let oldest = rows.last, oldest.date < History.cutoff(days: days) {
            Task {
                do {
                    apply(try await vault.prune(days))
                    sync(schedule.changed())
                } catch { report(error) }
            }
        }
    }

    func pollSync(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard ready, folder != nil else { return }
        sync(schedule.poll(now: now))
    }

    func allow() {
        consent = true
        defaults.set(true, forKey: "consent")
        start()
    }

    func toggleCapture() {
        paused.toggle()
        defaults.set(paused, forKey: "paused")
        version = NSPasteboard.general.changeCount
        stateChanged()
    }

    private func checkPasteboard() {
        let board = NSPasteboard.general
        guard recording, version != board.changeCount else { return }
        version = board.changeCount
        if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny {
            issue = tr(.clipboardDenied)
            stateChanged()
            return
        }
        do {
            guard let clip = try Clipboard.capture(board, app: NSWorkspace.shared.frontmostApplication),
                  version == board.changeCount else { return }
            var files = [URL]()
            if clip.kind == .file, clip.bundleID == "com.apple.finder",
               NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" {
                files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
                guard version == board.changeCount else { return }
            }
            Task { await saveCapture(clip, files: files) }
        } catch { report(error) }
    }

    func saveCapture(_ clip: Clip, files: [URL]) async {
        await saveChange {
            let result = try await vault.capture(clip, files: files, limitMB: defaults.integer(forKey: "syncLimitMB"),
                                                 syncFiles: folder != nil)
            apply(result.snapshot)
            return result.syncable
        }
    }

    // A copy can be waiting on the vault when the previous transfer finishes.
    private func saveChange(_ write: () async throws -> Bool) async {
        let instant = folder != nil && !syncStore.defaults.bool(forKey: "batchUploads")
        if instant { pendingWrites += 1 }
        defer {
            if instant {
                pendingWrites -= 1
                if pendingWrites == 0 && syncTask == nil { syncActivity(false) }
            }
        }
        do {
            if try await write() { sync(schedule.changed(), showActivity: true) }
        } catch { report(error) }
    }

    func write(_ clip: Clip, plain: Bool) -> Int? {
        guard !locked, Clipboard.write(clip, plain: plain, to: .general) else { return nil }
        version = NSPasteboard.general.changeCount
        return version
    }

    private func apply(_ snapshot: Vault.Snapshot) {
        guard snapshot.revision > revision else { return }
        revision = snapshot.revision
        guard rows != snapshot.rows else { return }
        rows = snapshot.rows
        filterRows(reset: false)
    }

    func filterRows(reset: Bool) {
        let search = ClipSearch(query, selected: selectedFilter)
        filter = search.filter
        filtered = rows.filter { $0.matches(query: search.text, filter: search.filter) }
        if reset || !filtered.contains(where: { $0.id == selected }) { selected = filtered.first?.id }
    }

    func selectFilter(_ kind: Kind?) {
        let search = ClipSearch(query, selected: selectedFilter)
        selectedFilter = kind
        if search.hasCategory {
            query = search.text
        } else {
            filterRows(reset: true)
        }
    }

    func browse() {
        selectedFilter = nil
        query = ""
        searching = false
    }

    func remove(_ ids: Set<UUID>) {
        guard !locked else { return }
        Task {
            await saveChange {
                apply(try await vault.delete(ids))
                return true
            }
        }
    }

    func shortcut(_ action: Action) -> Shortcut { shortcuts[action] ?? action.initial }
    func assign(_ value: Shortcut, to action: Action) -> String? {
        guard value.valid(for: action) else { return tr(.invalidShortcut) }
        if shortcuts.contains(where: { $0.key != action && $0.value.label == value.label }) {
            return tr(.conflict)
        }
        if shortcut(action) == value { return nil }
        if action == .history && !hotKey.register(value) { return tr(.conflict) }
        shortcuts[action] = value
        defaults.set(try? JSONEncoder().encode(value), forKey: action.rawValue)
        return nil
    }

    func authenticate(_ reason: String, success: @escaping () -> Void) {
        guard auth == nil else { return }
        let context = LAContext()
        auth = context
        Task {
            do {
                let allowed = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                guard auth === context else { return }
                auth = nil
                if allowed { success() }
            } catch {
                guard auth === context else { return }
                auth = nil
                if (error as? LAError)?.code != .userCancel { report(error) }
            }
        }
    }

    func unlock(then action: @escaping () -> Void) {
        guard locked else { action(); return }
        authenticate(tr(.unlockReason)) { [self] in
            locked = false
            stateChanged()
            action()
        }
    }

    func setLock(_ enabled: Bool) {
        authenticate(enabled ? tr(.protect) : tr(.unprotect)) { [self] in
            lockEnabled = enabled
            defaults.set(enabled, forKey: "lock")
            if enabled { lock() }
        }
    }

    func lock() {
        auth?.invalidate()
        auth = nil
        guard lockEnabled else { return }
        locked = true
        closeWindows()
        browse()
        stateChanged()
    }

    func setLogin(_ enabled: Bool) {
        Task {
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
                if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } catch { report(error) }
            login = SMAppService.mainApp.status == .enabled
        }
    }

    func configure(_ url: URL, provider: String, key: Data, joining: Bool) {
        guard !locked, !preparing, folder == nil else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do {
                let config = try Folder(provider: provider, url: url)
                folder = try await syncStore.connect(config, key: key, joining: joining, allowed: { !locked }) {
                    try await vault.prepare(config, key: key, joining: joining)
                }
                syncKey = key
                issue = nil
                sync(schedule.start())
            } catch { report(error) }
        }
    }

    func configure(_ server: ServerProfile, key: Data, joining: Bool) async throws {
        guard !locked, !preparing, folder == nil else { throw CancellationError() }
        preparing = true
        defer { preparing = false }
        folder = try await syncStore.connect(server: server, key: key, joining: joining, allowed: { !locked })
        syncKey = key
        issue = nil
        sync(schedule.start())
    }

    func disconnect() {
        let credential: String?
        do { credential = try syncStore.disconnect() }
        catch { report(error); return }
        syncAgain = []
        syncTask?.cancel()
        syncTask = nil
        syncID = nil
        syncActivity(false)
        if let credential {
            do { try Keys.forget(credential) } catch { report(error) }
        }
        folder = nil
        syncKey = nil
        syncStatus = ""
    }

    func syncNow() {
        sync(schedule.manual(), showActivity: true)
    }

    private func sync(_ direction: SyncDirection, showActivity: Bool = false) {
        guard !direction.isEmpty, let folder, ready else { return }
        guard let key = syncKey else { syncStatus = tr(.noKey); return }
        if showActivity { syncActivity(true) }
        if syncTask != nil { syncAgain.formUnion(direction); return }
        syncStatus = tr(.syncing)
        let id = UUID()
        syncID = id
        syncTask = Task {
            do {
                let snapshot = try await folder.synchronize(vault: vault, key: key, days: days,
                                                            limitMB: defaults.integer(forKey: "syncLimitMB"), direction: direction) {
                    DispatchQueue.main.async {
                        guard self.syncID == id else { return }
                        self.syncActivity(true)
                    }
                }
                apply(snapshot)
                if snapshot.pendingRemovals && !Task.isCancelled { schedule.retryUpload() }
                if !Task.isCancelled { syncStatus = tr(.synced, Date().formatted(date: .omitted, time: .standard)) }
            } catch {
                if !Task.isCancelled {
                    if direction.contains(.upload) { schedule.retryUpload() }
                    syncStatus = error.localizedDescription
                }
            }
            // Deliver start and finish in order even for an instant folder sync.
            DispatchQueue.main.async {
                guard self.syncID == id else { return }
                self.syncID = nil
                self.syncTask = nil
                let queued = self.syncAgain
                self.syncAgain = []
                if !queued.contains(.upload) && self.pendingWrites == 0 { self.syncActivity(false) }
                if !queued.isEmpty { self.sync(queued) }
            }
        }
    }

    func report(_ error: Error) {
        issue = error.localizedDescription
        stateChanged()
    }
}
