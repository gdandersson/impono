import SwiftUI
import Carbon.HIToolbox

struct Welcome: View {
    @ObservedObject var model: Model
    let start: () -> Void
    @State private var policy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(spacing: 10) {
                Brand(recording: model.recording)
                Text("Impono").font(.system(size: 18, weight: .semibold, design: .rounded))
                Spacer()
                Text(model.shortcut(.history).label).font(.system(size: 16, weight: .medium))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            }
            Text(tr(.welcome)).font(.system(size: 31, weight: .bold, design: .rounded))
            Text(tr(.introduction, model.shortcut(.history).label))
                .font(.system(size: 15)).foregroundStyle(Color.quiet).lineSpacing(3)
            VStack(alignment: .leading, spacing: 14) {
                detail("externaldrive", tr(.local), tr(.storage))
                detail("eye.slash", tr(.sensitive), tr(.secrets))
                detail(Brand.symbol(recording: true), tr(.control), tr(.indicator))
            }.padding(17).background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 15))
            HStack {
                Button(tr(.policy)) { policy = true }.buttonStyle(.plain).foregroundStyle(Color.mintInk)
                Spacer()
                Button(tr(.quit)) { NSApp.terminate(nil) }.buttonStyle(.plain).padding(.trailing, 10)
                Button(action: start) {
                    Text(tr(.enable)).fontWeight(.semibold).foregroundStyle(Color.surface)
                        .padding(.horizontal, 16).padding(.vertical, 10).background(Color.mintInk, in: Capsule())
                }.buttonStyle(.plain)
            }
        }
        .padding(32).padding(.top, 12).frame(width: 540)
        .foregroundStyle(.primary).background(Color.surface.ignoresSafeArea())
        .sheet(isPresented: $policy) { Policy() }
        .environment(\.locale, Message.locale)
        .environment(\.layoutDirection, Message.rightToLeft ? .rightToLeft : .leftToRight)
    }

    private func detail(_ icon: String, _ name: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Color.mintInk).frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).fontWeight(.semibold)
                Text(detail).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct Preferences: View {
    @ObservedObject var model: Model
    @State var tab: Message = .general
    var recoverSFTP = false
    @State private var permission = CGPreflightPostEventAccess()
    @State private var clear = false
    @State private var policy = false
    @State private var recording: Action?
    @State private var shortcutIssue = ""

    var body: some View {
        VStack(spacing: 0) {
            Picker(tr(.settings), selection: $tab) {
                ForEach([Message.general, .shortcuts, .sync, .privacy, .about], id: \.self) { Text(tr($0)).lineLimit(1) }
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 20).padding(.vertical, 15)
            if let issue = model.issue {
                HStack {
                    Text(issue).font(.callout).foregroundStyle(.orange)
                    Spacer()
                    Button(tr(.dismiss)) { model.issue = nil }
                }.padding(.horizontal)
            }
            if tab == .about {
                About(recording: model.recording)
            } else {
                Form {
                    switch tab {
                    case .general: general
                    case .shortcuts: shortcuts
                    case .sync: SyncSettings(model: model, recoverSFTP: recoverSFTP)
                    default: privacy
                    }
                }.formStyle(.grouped).id(model.language)
            }
            Divider()
            HStack(spacing: 7) {
                if tab != .about {
                    Brand(recording: model.recording, size: 16)
                    Text("Impono").font(.system(size: 14, weight: .semibold, design: .rounded))
                }
                Spacer()
                Button(tr(.quit)) { NSApp.terminate(nil) }
            }.padding(.horizontal, 20).padding(.vertical, 10)
        }
        .frame(width: 584, height: 558)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permission = CGPreflightPostEventAccess()
        }
        .alert(tr(.clearQuestion), isPresented: $clear) {
            Button(tr(.cancel), role: .cancel) {}
            Button(tr(.clear), role: .destructive) { model.remove(Set(model.rows.map(\.id))) }
        } message: { Text(tr(.clearWarning)) }
        .sheet(isPresented: $policy) { Policy() }
        .environment(\.locale, Message.locale)
        .environment(\.layoutDirection, Message.rightToLeft ? .rightToLeft : .leftToRight)
        .onChange(of: tab) { _, _ in recording = nil }
    }

    @ViewBuilder private var general: some View {
        Section {
            Picker(tr(.language), selection: $model.language) {
                Text(tr(.systemLanguage)).tag("")
                ForEach(AppLanguage.supported, id: \.self) { id in
                    Text(AppLanguage.name(id)).tag(id)
                }
            }
        }
        Section(tr(.clipboard)) {
            Toggle(tr(.capture), isOn: Binding(get: { !model.paused }, set: { _ in model.toggleCapture() }))
            Picker(tr(.retention), selection: $model.days) {
                ForEach([1, 3, 7, 14, 30, 60, 90, 180, 365], id: \.self) { Text(Message.retentionDays($0)).tag($0) }
            }
            Toggle(tr(.login), isOn: Binding(get: { model.login }, set: model.setLogin))
        }
        Section {
            if permission {
                Label(tr(.access), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                LabeledContent(tr(.paste)) {
                    Button(tr(.request)) {
                        CGRequestPostEventAccess()
                        permission = CGPreflightPostEventAccess()
                    }
                }
                Text(tr(.pasteInfo) + " " + tr(.relaunchHint))
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button(tr(.relaunch)) { Application.relaunch() }
                    Button(tr(.showApp)) {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                }
            }
        }
        Section {
            Toggle(tr(.automatic), isOn: $model.previews)
            Text(tr(.previewInfo))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var shortcuts: some View {
        Section(tr(.shortcuts)) {
            ForEach(Action.allCases, id: \.self) { action in
                LabeledContent(action.title) {
                    Button(recording == action ? tr(.recordShortcut) : model.shortcut(action).label) {
                        shortcutIssue = ""
                        recording = action
                    }.frame(minWidth: 105)
                    Button(tr(.reset)) { shortcutIssue = model.assign(action.initial, to: action) ?? "" }
                        .disabled(model.shortcut(action) == action.initial)
                }
            }
            if recording != nil {
                Recorder { event in
                    guard let action = recording else { return }
                    recording = nil
                    if event.keyCode != kVK_Escape { shortcutIssue = model.assign(Shortcut(event), to: action) ?? "" }
                }.frame(height: 1)
            }
            if !shortcutIssue.isEmpty { Text(shortcutIssue).foregroundStyle(.orange) }
        }
        Section(tr(.inHistory)) {
            LabeledContent(tr(.select), value: "←  →")
            LabeledContent(tr(.search), value: tr(.type))
            LabeledContent(tr(.exitSearch), value: "Esc")
            LabeledContent(tr(.deleteSelected), value: "⌫")
        }
    }

    @ViewBuilder private var privacy: some View {
        Section {
            Toggle(tr(.lockHistory), isOn: Binding(get: { model.lockEnabled }, set: model.setLock))
            Text(tr(.lockInfo))
                .font(.callout).foregroundStyle(.secondary)
        }
        Section {
            LabeledContent(tr(.saved) + " (\(model.rows.count))") {
                Button(tr(.clear) + "…", role: .destructive) { clear = true }.disabled(model.rows.isEmpty)
            }
            Text(tr(.secrets))
                .font(.callout).foregroundStyle(.secondary)
            Button(tr(.policy)) { policy = true }
        }
    }
}

struct About: View {
    let recording: Bool
    static let repository = URL(string: "https://github.com/gdandersson/impono")!

    static func versionLabel(_ info: [String: Any]?) -> String? {
        guard let version = info?["CFBundleShortVersionString"] as? String,
              let build = info?["CFBundleVersion"] as? String else { return nil }
        return String(format: tr(.versionBuild), version, build)
    }

    static func credit(_ template: String) -> AttributedString {
        let address = repository.absoluteString
        var text = AttributedString(template.replacingOccurrences(of: "%@", with: address))
        if let range = text.range(of: address) {
            text[range].link = repository
        }
        return text
    }

    var body: some View {
        VStack(spacing: 16) {
            Brand(recording: recording, size: 52)
                .frame(width: 96, height: 96)
                .background(Color.mintInk.opacity(0.10), in: RoundedRectangle(cornerRadius: 24))
            VStack(spacing: 5) {
                Text("Impono").font(.system(size: 28, weight: .bold, design: .rounded))
                if let version = Self.versionLabel(Bundle.main.infoDictionary) {
                    Text(version).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Text(Self.credit(tr(.aboutCredit)))
                .font(.system(size: 14))
                .lineSpacing(5)
                .multilineTextAlignment(.center)
                .tint(Color.linkInk)
                .frame(maxWidth: 450)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Recorder: NSViewRepresentable {
    let receive: (NSEvent) -> Void
    final class KeyView: NSView {
        var receive: ((NSEvent) -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { self.window?.makeFirstResponder(self) }
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else { return false }
            receive?(event)
            return true
        }
        override func keyDown(with event: NSEvent) { receive?(event) }
    }
    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.receive = receive
        return view
    }
    func updateNSView(_ view: KeyView, context: Context) { view.receive = receive }
}

struct SyncSettings: View {
    @ObservedObject var model: Model
    let recoverSFTP: Bool
    @State private var provider: String
    @State private var setup = SyncSetup()
    @State private var reveal = false
    @State private var copied = false

    init(model: Model, recoverSFTP: Bool = false) {
        self.model = model
        self.recoverSFTP = recoverSFTP
        _provider = State(initialValue: recoverSFTP ? "SFTP" : "iCloud Drive")
    }

    var body: some View {
        Section { SyncPreferences() }
        if let folder = model.folder {
            Section(tr(.connected)) {
                LabeledContent(folder.provider == "Other folder" ? tr(.other) : folder.provider, value: folder.name)
                Text(model.syncStatus).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button(tr(.syncNow)) { model.syncNow() }
                    Button(tr(.disconnect)) { model.disconnect(); reveal = false }
                }
            }
            Section(tr(.connect)) {
                Text(tr(.joinInfo))
                if reveal {
                    Text(model.displayedKey).environment(\.layoutDirection, .leftToRight).font(.system(.caption, design: .monospaced))
                    Button(copied ? tr(.keyCopied) : tr(.copyKey)) {
                        let item = NSPasteboardItem()
                        item.setString(model.displayedKey, forType: .string)
                        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([item])
                        copied = true
                    }
                } else {
                    Button(tr(.showKey)) { reveal = true }
                }
            }.onAppear { setup = SyncSetup() }
        } else {
            Section(tr(.syncOff)) {
                Picker(tr(.service), selection: $provider) {
                    ForEach(["iCloud Drive", "Google Drive", "Other folder", "SFTP", "FTP"], id: \.self) { Text($0 == "Other folder" ? tr(.other) : $0) }
                }
                if provider != "FTP" && provider != "SFTP" {
                    Text(tr(.folderInfo)).font(.callout).foregroundStyle(.secondary)
                    SyncSetupFields(setup: $setup)
                }
            }.onAppear {
                guard !setup.loaded else { return }
                do { setup.offer(try model.syncStore.savedKey()) }
                catch { model.report(error) }
                if recoverSFTP { setup.joining = true }
            }.disabled(model.preparing)
            Section {
                Text(tr(.syncInfo))
                    .font(.callout).foregroundStyle(.secondary)
                if provider == "FTP" || provider == "SFTP" {
                    ServerForm(service: provider, setup: $setup) { server, secret, joining in
                        try await model.configure(server, key: secret, joining: joining)
                    }.id(provider).disabled(model.preparing)
                    if model.preparing { ProgressView() }
                } else {
                    Button(tr(.choose)) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        panel.prompt = tr(.enableSync)
                        panel.message = tr(.parent)
                        if panel.runModal() == .OK, let url = panel.url {
                            if let secret = setup.secret() {
                                model.configure(url, provider: provider, key: secret, joining: setup.joining)
                            }
                        }
                    }.disabled(model.preparing || !setup.valid)
                }
            }
        }
    }
}

struct Policy: View {
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(tr(.policyTitle)).font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    ForEach([Message.dataPolicy, .localPolicy, .cloudPolicy, .webPolicy, .deletePolicy], id: \.self) {
                        Text(tr($0)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.frame(height: 390)
            HStack { Spacer(); Button(tr(.done)) { dismiss() }.keyboardShortcut(.defaultAction) }
        }.frame(width: 445).fixedSize(horizontal: false, vertical: true).padding(25)
    }
}
