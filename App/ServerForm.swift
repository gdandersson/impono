import SwiftUI

struct SyncSetup {
    private(set) var loaded = false
    var joining = false
    var input = ""
    var savedKey: Data?
    var reuse = false

    mutating func offer(_ key: Data?) {
        loaded = true
        savedKey = key
        joining = key != nil
        reuse = joining
        input = ""
    }

    var valid: Bool { loaded && (!joining || secret()?.count == 32) }

    func secret() -> Data? {
        guard joining else { return Keys.random() }
        if reuse { return savedKey }
        return Data(base64Encoded: input.trimmingCharacters(in: .whitespacesAndNewlines))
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
        if setup.joining {
            if setup.savedKey != nil {
                Toggle(tr(.reuseKey), isOn: $setup.reuse)
            }
            if !setup.reuse {
                SecureField(tr(.enterKey), text: $setup.input)
                    #if os(iOS)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    #endif
            }
        }
    }
}

struct ServerForm: View {
    @State private var server: ServerProfile
    @State private var confirmed = false
    @State private var reading = false
    @State private var testing = false
    @State private var connected = false
    @State private var error = ""
    let setup: SyncSetup
    let connect: (ServerProfile, Data) -> Void

    private var canConnect: Bool { server.valid && confirmed && !reading && !testing }

    init(service: String, setup: SyncSetup, connect: @escaping (ServerProfile, Data) -> Void) {
        _server = State(initialValue: ServerProfile(service: service, port: service == "FTP" ? "21" : "22"))
        self.setup = setup
        self.connect = connect
    }

    private func clearResult() {
        connected = false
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
            }
        }
        Button(tr(testing ? .testingConnection : .testConnection)) {
            clearResult()
            testing = true
            Task {
                defer { testing = false }
                do {
                    try await server.testConnection()
                    connected = true
                } catch ServerError.changed {
                    reset()
                    error = tr(.hostChanged)
                } catch {
                    self.error = tr(.connectionFailed)
                }
            }
        }
        .disabled(!canConnect)
        .onChange(of: server.username) { _, _ in clearResult() }
        .onChange(of: server.password) { _, _ in clearResult() }
        .onChange(of: server.path) { _, _ in clearResult() }
        .onChange(of: confirmed) { _, _ in connected = false }
        if connected {
            Label(tr(.connectionOK), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else if !error.isEmpty {
            Text(error).foregroundStyle(.orange)
        }
        Button(tr(.enableSync)) {
            guard let secret = setup.secret() else { return }
            connect(server, secret)
        }.disabled(!canConnect || !setup.valid)
    }
}
