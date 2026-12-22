import SwiftUI
import LocalAuthentication
import ServiceManagement
#if SWIFT_PACKAGE
import ImponoCore
#endif

extension Kind {
    var filterTitle: String {
        switch self {
        case .text: tr(.text)
        case .image: tr(.images)
        case .code: tr(.code)
        case .link: tr(.links)
        case .color: tr(.colors)
        case .file: tr(.files)
        }
    }
}

/// Keep the editor text intact while a category is being typed. "image" can
/// become "images", "images notes" or "imagery" without swallowing keystrokes.
struct ClipSearch {
    let filter: Kind?
    let text: String
    let hasCategory: Bool

    init(_ input: String, selected: Kind?) {
        let tokens = input.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
        guard let token = tokens.first else {
            filter = selected
            text = ""
            hasCategory = false
            return
        }
        let first = String(token)
        let locale = Message.locale
        func matches(_ name: String) -> Bool {
            first.compare(name, options: [.caseInsensitive, .widthInsensitive], locale: locale) == .orderedSame
        }

        if matches(tr(.all)) || matches("all") {
            filter = nil
        } else if let kind = Kind.allCases.first(where: { kind in
            matches(kind.filterTitle) || matches(kind.title) || matches(kind.rawValue)
                || matches(kind.rawValue + "s") || (kind == .color && (matches("colour") || matches("colours")))
        }) {
            filter = kind
        } else {
            filter = selected
            text = input
            hasCategory = false
            return
        }
        text = tokens.count > 1 ? String(tokens[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        hasCategory = true
    }
}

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
    @Published private(set) var preparing = false
    private var syncKey: Data?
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
            Task { do { apply(try await vault.prune(days)) } catch { report(error) } }
        }
    }
    @Published var folder: Folder?
    @Published var syncStatus = ""
    var recording: Bool { consent && !paused && ready }
    var displayedKey: String { locked ? "" : syncKey?.base64EncodedString() ?? "" }

    init() {
        if days < 1 { days = 30 }
        for action in Action.allCases {
            shortcuts[action] = defaults.data(forKey: action.rawValue).flatMap {
                try? JSONDecoder().decode(Shortcut.self, from: $0)
            } ?? action.initial
        }
        if let data = defaults.data(forKey: "folder") {
            folder = try? JSONDecoder().decode(Folder.self, from: data)
        }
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
                    syncKey = try Keys.read("Sync")
                    sync()
                }
            } catch { report(error) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPasteboard() }
        }
        timer?.tolerance = 0.08
        maintenance = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.maintain() }
        }
        maintenance?.tolerance = 3
    }

    func maintain() {
        guard ready else { return }
        if let oldest = rows.last, oldest.date < History.cutoff(days: days) {
            Task { do { apply(try await vault.prune(days)) } catch { report(error) } }
        }
        sync()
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
            Task {
                do { apply(try await vault.insert(clip)) } catch { report(error) }
            }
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
        Task { do { apply(try await vault.delete(ids)); sync() } catch { report(error) } }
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
                try await vault.prepare(config, key: key, joining: joining)
                guard !locked else { return }
                try Keys.save(key, as: "Sync")
                defaults.set(try JSONEncoder().encode(config), forKey: "folder")
                syncKey = key
                folder = config
                issue = nil
                sync()
            } catch { report(error) }
        }
    }

    func disconnect() {
        syncTask?.cancel()
        syncTask = nil
        defaults.removeObject(forKey: "folder")
        folder = nil
        syncKey = nil
        syncStatus = ""
    }

    func sync() {
        guard let folder, ready, syncTask == nil else { return }
        guard let key = syncKey else { syncStatus = tr(.noKey); return }
        syncStatus = tr(.syncing)
        syncTask = Task {
            defer { if !Task.isCancelled { syncTask = nil } }
            do {
                let snapshot = try await vault.sync(folder, key: key, days: days)
                apply(snapshot)
                if !Task.isCancelled { syncStatus = tr(.synced, Date().formatted(date: .omitted, time: .standard)) }
            } catch {
                if !Task.isCancelled { syncStatus = error.localizedDescription }
            }
        }
    }

    func report(_ error: Error) {
        issue = error.localizedDescription
        stateChanged()
    }
}
