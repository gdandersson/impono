import SwiftUI

struct SyncPreferences: View {
    @AppStorage("syncLimitMB") private var limit = 0
    @AppStorage("downloadIntervalSeconds") private var interval = SyncSchedule.defaultSeconds
    @AppStorage("batchUploads") private var batch = false

    var body: some View {
        LabeledContent(tr(.downloadInterval)) {
            TextField(tr(.downloadInterval), value: $interval, format: .number.grouping(.never))
                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 88)
                .onChange(of: interval) { _, value in
                    interval = value > 0 ? min(value, Int(Int32.max)) : SyncSchedule.defaultSeconds
                }
        }
        Picker(tr(.uploads), selection: $batch) {
            Text(tr(.instant)).tag(false)
            Text(tr(.batchUploads)).tag(true)
        }
        LabeledContent(tr(.syncLimit)) {
            TextField(tr(.syncLimit), value: $limit, format: .number.grouping(.never))
                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 88)
                .onChange(of: limit) { _, value in limit = min(Int(Int32.max), max(0, value)) }
            Text("MB")
        }
        Text(tr(.syncLimitInfo)).font(.footnote).foregroundStyle(.secondary)
    }
}

struct SyncSetup {
    private(set) var loaded = false
    var joining = false
    var input = ""
    var savedKey: Data?
    var reuse = false
    var reuseForCreation = false

    mutating func offer(_ key: Data?) {
        loaded = true
        savedKey = key
        joining = key != nil
        reuse = joining
        reuseForCreation = false
        input = ""
    }

    var joinKey: Data? {
        guard joining else { return nil }
        return reuse ? savedKey : Data(base64Encoded: input.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var valid: Bool {
        guard loaded else { return false }
        if joining { return joinKey?.count == 32 }
        return !reuseForCreation || savedKey?.count == 32
    }

    func secret() -> Data? {
        guard valid else { return nil }
        if joining { return joinKey }
        return reuseForCreation ? savedKey : Keys.random()
    }
}

struct SyncSetupFields: View {
    @Binding var setup: SyncSetup

    var body: some View {
        Picker(tr(.setup), selection: $setup.joining) {
            Text(tr(.create)).tag(false)
            Text(tr(.join)).tag(true)
        }
        #if os(macOS)
        .pickerStyle(.segmented)
        #endif
        if setup.savedKey != nil {
            Text(tr(.savedKeyHint)).font(.footnote).foregroundStyle(.secondary)
            if setup.joining {
                Toggle(tr(.reuseKey), isOn: $setup.reuse)
            } else {
                Toggle(tr(.reuseKey), isOn: $setup.reuseForCreation)
            }
        }
        if setup.joining && !setup.reuse {
            SecureField(tr(.enterKey), text: $setup.input)
                #if os(iOS)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                #endif
        }
    }
}

struct ServerForm: View {
    @State private var server: ServerProfile
    @State private var confirmed = false
    @State private var reading = false
    @State private var testing = false
    @State private var browsing = false
    @State private var success: Message?
    @State private var resolvedParent: String?
    @State private var revision = UUID()
    @State private var error = ""
    @Binding var setup: SyncSetup
    let connect: (ServerProfile, Data, Bool) async throws -> Void

    private var canConnect: Bool { server.valid && confirmed && !reading && !testing }

    init(service: String, setup: Binding<SyncSetup>, connect: @escaping (ServerProfile, Data, Bool) async throws -> Void) {
        _server = State(initialValue: ServerProfile(service: service, port: service == "FTP" ? "21" : "22"))
        _setup = setup
        self.connect = connect
    }

    private func clearResult() {
        revision = UUID()
        success = nil
        resolvedParent = nil
        error = ""
    }

    private func reset() {
        confirmed = false
        server.fingerprint = ""
        clearResult()
    }

    var body: some View {
        Group {
            TextField(tr(.host), text: $server.host)
                .onChange(of: server.host) { _, _ in reset() }
            LabeledContent(tr(.port)) {
                TextField(tr(.port), text: $server.port).labelsHidden()
                    .onChange(of: server.port) { _, _ in reset() }
            }
            TextField(tr(.username), text: $server.username)
            SecureField(tr(.password), text: $server.password)
            LabeledContent(tr(.path)) {
                TextField(tr(.path), text: $server.path).labelsHidden()
            }
            Text(tr(.serverInfo)).font(.footnote).foregroundStyle(.secondary)
        }
        .autocorrectionDisabled()
        #if os(iOS)
        .textInputAutocapitalization(.never)
        #endif
        .disabled(reading || testing)

        if server.service == "FTP" {
            Toggle(tr(.ftpWarning), isOn: $confirmed).foregroundStyle(.orange).disabled(testing)
        } else {
            Button(tr(.readHostKey)) {
                reset()
                reading = true
                Task {
                    defer { reading = false }
                    do { server.fingerprint = try await SFTPFiles.fingerprint(server) }
                    catch { self.error = error.localizedDescription }
                }
            }.disabled(!server.endpointValid || reading || testing)
            if reading { ProgressView() }
            if !server.fingerprint.isEmpty {
                Text(server.fingerprint).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).environment(\.layoutDirection, .leftToRight)
                Toggle(tr(.verifyHostKey), isOn: $confirmed).disabled(testing)
                Button {
                    browsing = true
                } label: {
                    Label(tr(.browseServer), systemImage: "folder")
                }
                .disabled(!canConnect)
                .sheet(isPresented: $browsing) {
                    SFTPFolderPicker(profile: server) { path in
                        clearResult()
                        server.path = path
                    }
                }
            }
        }
        SyncSetupFields(setup: $setup).disabled(reading || testing)
        Button(tr(testing ? .testingConnection : .testConnection)) {
            clearResult()
            let request = revision
            let key = setup.valid ? setup.joinKey : nil
            let profile = server
            testing = true
            Task {
                defer { testing = false }
                do {
                    let parent = try await profile.testConnection(joiningWith: key)
                    guard revision == request else { return }
                    resolvedParent = parent
                    success = key == nil ? .connectionOK : .archiveVerified
                } catch {
                    guard revision == request else { return }
                    show(error)
                }
            }
        }
        .disabled(!canConnect)
        .onChange(of: server.username) { _, _ in clearResult() }
        .onChange(of: server.password) { _, _ in clearResult() }
        .onChange(of: server.path) { _, _ in clearResult() }
        .onChange(of: confirmed) { _, _ in clearResult() }
        .onChange(of: setup.joining) { _, _ in clearResult() }
        .onChange(of: setup.joinKey) { _, _ in clearResult() }
        if let success {
            Label(tr(success), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green).fixedSize(horizontal: false, vertical: true)
            if let resolvedParent {
                LabeledContent(tr(.path)) {
                    Text(verbatim: resolvedParent).textSelection(.enabled).environment(\.layoutDirection, .leftToRight)
                }
            }
        } else if !error.isEmpty {
            Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        Button(tr(.enableSync)) {
            guard let secret = setup.secret() else { return }
            clearResult()
            let profile = server
            let joining = setup.joining
            Task {
                do { try await connect(profile, secret, joining) }
                catch { show(error) }
            }
        }.disabled(!canConnect || !setup.valid)
    }

    private func show(_ failure: Error) {
        clearResult()
        switch failure {
        case ServerError.changed: reset(); error = tr(.hostChanged)
        case ServerError.connection: error = tr(.connectionFailed)
        default: error = failure.localizedDescription
        }
    }
}

private struct SFTPFolderPicker: View {
    let profile: ServerProfile
    let select: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var trail: [String]
    @State private var listing: (parent: String, folders: [String])?
    @State private var problem: String?

    init(profile: ServerProfile, select: @escaping (String) -> Void) {
        self.profile = profile
        self.select = select
        _trail = State(initialValue: profile.path == "." ? [] : [profile.path])
    }

    private var path: String { trail.last ?? "." }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr(.parent)).font(.headline)
            HStack {
                Button {
                    listing = nil
                    problem = nil
                    trail.removeLast()
                } label: {
                    Image(systemName: "arrow.backward")
                }
                .accessibilityLabel(tr(.navigate))
                .disabled(trail.isEmpty)
                Text(verbatim: listing?.parent ?? path).font(.body.monospaced())
                    .environment(\.layoutDirection, .leftToRight).textSelection(.enabled)
            }
            List {
                if let listing {
                    if listing.folders.isEmpty { Text(tr(.noSubfolders)).foregroundStyle(.secondary) }
                    ForEach(listing.folders, id: \.self) { name in
                        Button {
                            let prefix = listing.parent.hasSuffix("/") ? listing.parent : listing.parent + "/"
                            self.listing = nil
                            trail.append(prefix + name)
                        } label: {
                            HStack {
                                Image(systemName: "folder").foregroundStyle(Color.accentColor)
                                Text(verbatim: name)
                                Spacer()
                                Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .disabled(name == "Impono History")
                    }
                } else if let problem {
                    Text(problem).foregroundStyle(.orange)
                } else {
                    ProgressView()
                }
            }.listStyle(.plain)
            HStack {
                Button(tr(.cancel)) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(tr(.useFolder)) {
                    guard let listing else { return }
                    select(listing.parent)
                    dismiss()
                }.disabled(listing == nil).keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        #if os(macOS)
        .frame(width: 460, height: 360)
        #endif
        .task(id: path) {
            var request = profile
            request.path = path
            do {
                let result = try await SFTPFiles.browse(request)
                guard !Task.isCancelled else { return }
                listing = result
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
            }
        }
    }
}
