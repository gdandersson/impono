import SwiftUI
import UniformTypeIdentifiers

struct MobilePreferences: View {
    @ObservedObject var model: MobileModel
    @State private var setup = SyncSetup()
    @State private var service = "iCloud Drive"
    @State private var choosing = false
    @State private var clearing = false
    @State private var reveal = false
    private let repository = "https://github.com/gdandersson/impono"

    var body: some View {
        NavigationStack {
            Form {
                Section(tr(.general)) {
                    Picker(tr(.language), selection: $model.language) {
                        Text(tr(.systemLanguage)).tag("")
                        ForEach(AppLanguage.supported, id: \.self) { Text(AppLanguage.name($0)).tag($0) }
                    }
                    Toggle(tr(.capture), isOn: $model.monitor)
                    Picker(tr(.retention), selection: $model.days) {
                        ForEach([1,3,7,14,30,60,90,180,365], id: \.self) { Text(Message.retentionDays($0)).tag($0) }
                    }.onChange(of: model.days) { _, _ in Task { await model.refresh() } }
                    Toggle(tr(.automatic), isOn: $model.automatic)
                    Text(tr(.previewInfo)).font(.footnote).foregroundStyle(.secondary)
                }
                Section(tr(.shortcuts)) {
                    Picker(tr(.saveClipboard), selection: $model.saveKey) {
                        ForEach(["v","g","k","b","h"], id: \.self) { Text("⇧⌘" + $0.uppercased()) }
                    }
                    Picker(tr(.copy), selection: $model.useTab) {
                        Text("↩").tag(false)
                        Text("⇥").tag(true)
                    }
                    Picker(tr(.plain), selection: $model.useOption) {
                        Text(model.useTab ? "⇧⇥" : "⇧↩").tag(false)
                        Text(model.useTab ? "⌥⇥" : "⌥↩").tag(true)
                    }
                }
                Section(tr(.privacy)) {
                    Toggle(tr(.lockHistory), isOn: Binding(get: { model.protection }, set: { enabled in
                        Task { await model.authenticate(enable: enabled) }
                    }))
                    Text(tr(.secrets)).font(.footnote).foregroundStyle(.secondary)
                    Button(tr(.clear), role: .destructive) { clearing = true }
                        .confirmationDialog(tr(.clearQuestion), isPresented: $clearing, titleVisibility: .visible) {
                            Button(tr(.clear), role: .destructive) { Task { await model.remove(Set(model.rows.map(\.id))) } }
                        } message: { Text(tr(.clearWarning)) }
                }
                sync
                Section(tr(.about)) {
                    Label("Impono", systemImage: "clipboard.fill").font(.title2.bold()).foregroundStyle(.teal)
                    if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                       let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                        Text(String(format: tr(.versionBuild), version, build))
                    }
                    Text(tr(.aboutCredit, ""))
                    Link(repository, destination: URL(string: repository)!)
                }
            }
            .navigationTitle(tr(.settings)).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(tr(.done)) { model.settings = false } }
            .alert("Impono", isPresented: Binding(get: { model.issue != nil }, set: { if !$0 { model.issue = nil } })) {
                Button(tr(.done)) { model.issue = nil }
            } message: { Text(model.issue ?? "") }
        }
    }

    var sync: some View {
        Section(tr(.sync)) {
            Text(tr(.syncInfo)).font(.footnote)
            if let folder = model.folder {
                Label(folder.provider + " · " + folder.name, systemImage: "folder")
                Text(model.status).font(.footnote)
                Button(tr(.syncNow)) { Task { await model.refresh() } }
                DisclosureGroup(tr(.showKey), isExpanded: $reveal) {
                    if reveal, let secret = try? model.syncStore.savedKey() {
                        Text(secret.base64EncodedString()).font(.system(.caption, design: .monospaced))
                        Text(tr(.joinInfo)).font(.footnote)
                        Button(tr(.copyKey)) {
                            UIPasteboard.general.setItems([["public.utf8-plain-text": secret.base64EncodedString(),
                                                           "com.impono.private": Data([1])]],
                                                         options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
                        }
                    }
                }
                Button(tr(.disconnect), role: .destructive) { model.disconnect() }
            } else {
                Picker(tr(.service), selection: $service) {
                    ForEach(["iCloud Drive", "Google Drive", "OneDrive", tr(.other), "SFTP", "FTP"], id: \.self) { Text($0) }
                }
                SyncSetupFields(setup: $setup).onAppear {
                    guard !setup.loaded else { return }
                    do { setup.offer(try model.syncStore.savedKey()) }
                    catch { model.issue = error.localizedDescription }
                }
                if service == "FTP" || service == "SFTP" {
                    ServerForm(service: service, setup: setup) { server, secret in
                        Task {
                            await model.connect(server, key: secret, joining: setup.joining)
                            if model.folder != nil { setup = SyncSetup() }
                        }
                    }.id(service)
                } else {
                    Text(tr(.folderInfo)).font(.footnote)
                    Button(tr(.choose)) { choosing = true }.disabled(!setup.valid)
                        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                            if case let .success(url) = result {
                                Task {
                                    guard let secret = setup.secret() else { return }
                                    await model.connect(url, provider: service, joining: setup.joining, key: secret)
                                    if model.folder != nil { setup = SyncSetup() }
                                }
                            }
                        }
                }
            }
        }.disabled(model.busy)
    }
}
