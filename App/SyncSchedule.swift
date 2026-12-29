import Foundation

struct SyncDirection: OptionSet, Sendable {
    let rawValue: Int
    static let download = Self(rawValue: 1)
    static let upload = Self(rawValue: 2)
    static let both: Self = [.download, .upload]
}

// Use independent monotonic clocks. A download must never flush a batch early.
struct SyncSchedule {
    static let defaultSeconds = 30
    static let batchSeconds: TimeInterval = 30
    private let defaults: UserDefaults
    private var lastDownload: TimeInterval
    private var lastBatch: TimeInterval
    private var batching: Bool
    private var pending = false

    init(defaults: UserDefaults = .standard, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.defaults = defaults
        lastDownload = now
        lastBatch = now
        batching = defaults.bool(forKey: "batchUploads")
    }

    mutating func start(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> SyncDirection {
        self = Self(defaults: defaults, now: now)
        // The archive may contain unsent items from before a restart.
        pending = batching
        return batching ? .download : .both
    }

    mutating func changed() -> SyncDirection {
        pending = defaults.bool(forKey: "batchUploads")
        return pending ? [] : .upload
    }

    mutating func poll(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> SyncDirection {
        var due: SyncDirection = []
        let seconds = defaults.integer(forKey: "downloadIntervalSeconds")
        let batch = defaults.bool(forKey: "batchUploads")
        if batch != batching {
            batching = batch
            lastBatch = now
            if !batch && pending { due.insert(.upload) }
        }
        let interval = TimeInterval(seconds > 0 ? seconds : Self.defaultSeconds)
        if now - lastDownload >= interval {
            lastDownload += floor((now - lastDownload) / interval) * interval
            due.insert(.download)
            if !batch { due.insert(.upload) } // Retry offline changes.
        }
        if batch && now - lastBatch >= Self.batchSeconds {
            lastBatch += floor((now - lastBatch) / Self.batchSeconds) * Self.batchSeconds
            if pending { due.insert(.upload) }
        }
        if due.contains(.upload) { pending = false }
        return due
    }

    mutating func manual() -> SyncDirection {
        pending = false
        return .both
    }

    mutating func retryUpload() { pending = true }
}
