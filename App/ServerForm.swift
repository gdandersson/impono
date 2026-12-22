import SwiftUI

struct ServerForm: View {
    @State private var server: ServerProfile
    @State private var confirmed = false
    @State private var reading = false
    @State private var testing = false
    @State private var connected = false
    @State private var error = ""
    let joining: Bool
    @Binding var key: String
    let connect: (ServerProfile, Data) -> Void

    private var canConnect: Bool { server.valid && confirmed && !reading && !testing }

    init(service: String, joining: Bool, key: Binding<String>, connect: @escaping (ServerProfile, Data) -> Void) {
        _server = State(initialValue: ServerProfile(service: service, port: service == "FTP" ? "21" : "22"))
        self.joining = joining
        _key = key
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
            let input = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let secret = joining ? Data(base64Encoded: input) : Keys.random() else { return }
            connect(server, secret)
        }.disabled(!canConnect ||
                   (joining && Data(base64Encoded: key.trimmingCharacters(in: .whitespacesAndNewlines))?.count != 32))
    }
}
