import Foundation

enum AppLanguage {
    static let preferenceKey = "displayLanguage"
    static let supported = ["en", "cs", "da", "nl", "fr", "de", "he", "it", "ja", "ko",
                            "pl", "pt", "ru", "zh-Hans", "es", "zh-Hant", "sv", "nb", "fi"]

    static var selection: String {
        guard let id = UserDefaults.standard.string(forKey: preferenceKey), supported.contains(id) else { return "" }
        return id
    }

    static func name(_ id: String) -> String {
        Locale(identifier: id).localizedString(forIdentifier: id) ?? id
    }

    // Resolve the actual resource URL so both Xcode and SwiftPM folder casing work.
    static let bundles: [String: Bundle] = supported.reduce(into: [:]) { result, id in
        if let file = Message.bundle.url(forResource: "Localizable", withExtension: "strings",
                                         subdirectory: nil, localization: id) {
            result[id] = Bundle(url: file.deletingLastPathComponent())
        }
    }

    static var current: Bundle { bundles[selection] ?? Message.bundle }
}

enum Message: String, CaseIterable {
    case syncLimit, syncLimitInfo, downloadInterval, uploads, instant, batchUploads
    case host, port, username, password, path, ftpWarning, readHostKey, verifyHostKey
    case hostChanged, invalidServer, serverError, serverInfo
    case browseServer, useFolder, createDenied, noSubfolders, receivedViaSync
    case historyDirectory, missingServerHistory, historyMarker, createHistoryError, writeHistoryError, renameHistoryError, archiveVerified, savedKeyHint
    case testConnection, testingConnection, connectionOK, connectionFailed
    case saveClipboard, mobileTip
    case about, aboutCredit, versionBuild, language, systemLanguage, pasteDenied, relaunchHint, relaunch, showApp
    case edit, cut, copy, paste, selectAll, quit, recording, inactive, unlock, show, lock, resume, pause, issue, settings, setupApp, copied
    case history, all, text, images, code, links, colors, files, image, link, color, file, unknown, document, searchField, empty, noResults, emptyTip, retry
    case move, navigate, results, close, autoPaste, plain, remove, unavailable, preview, contact
    case welcome, introduction, local, storage, sensitive, secrets, control, indicator, policy, enable
    case general, shortcuts, sync, privacy, dismiss, clearQuestion, cancel, clear, clearWarning, clipboard, capture, retention, login, access, request, pasteInfo, automatic, previewInfo
    case plainPaste, recordShortcut, reset, inHistory, select, search, type, exitSearch, deleteSelected, lockHistory, lockInfo, saved
    case reuseKey, connected, syncNow, disconnect, connect, joinInfo, keyCopied, copyKey, showKey, syncOff, service, other, folderInfo, setup, create, join, enterKey, syncInfo, choose, enableSync, parent
    case policyTitle, dataPolicy, localPolicy, cloudPolicy, webPolicy, deletePolicy, done
    case tooBig, busy, clipboardDenied, invalidShortcut, conflict, unlockReason, protect, unprotect, noKey, syncing, synced
    case keychain, missingKey, wrongKey, folderError, invalidFile, notFound

    static var bundle: Bundle {
        #if SWIFT_PACKAGE
        .module
        #else
        .main
        #endif
    }

    static var locale: Locale {
        let id = AppLanguage.selection
        return id.isEmpty ? .autoupdatingCurrent : Locale(identifier: id)
    }

    static var rightToLeft: Bool {
        let id = AppLanguage.selection
        let effective = id.isEmpty ? (bundle.preferredLocalizations.first ?? "en") : id
        return Locale(identifier: effective).language.characterDirection == .rightToLeft
    }

    static func retentionDays(_ days: Int) -> String {
        var calendar = Calendar.current
        calendar.locale = locale
        let formatter = DateComponentsFormatter()
        formatter.calendar = calendar
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.day]
        return formatter.string(from: DateComponents(day: days)) ?? days.formatted()
    }
}

func tr(_ key: Message, _ value: String? = nil) -> String {
    let template = AppLanguage.current.localizedString(forKey: key.rawValue, value: nil, table: nil)
    guard let value else { return template }
    return template.replacingOccurrences(of: "%@", with: value)
}
