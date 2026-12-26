#if os(macOS)
import AppKit
import Darwin
import Network
import SwiftUI

/// The user opts into a fixed, private destination inside the app container.
/// Persist only the preference, never the session token or a sandbox bookmark.
final class StudioMCPTokenFile {
    private static let enabledKey = "mesquette.mcp.writeApplicationSupportToken"
    private let defaults: UserDefaults
    private let directory: URL
    private var url: URL { directory.appendingPathComponent("token.txt") }

    init(defaults: UserDefaults = .standard, supportDirectory: URL = .applicationSupportDirectory) {
        self.defaults = defaults
        directory = supportDirectory.appendingPathComponent("Mesquette/MCP", isDirectory: true)
    }

    var hasDestination: Bool { defaults.bool(forKey: Self.enabledKey) }
    var displayPath: String? { hasDestination ? url.path : nil }

    private func writeInPlace(_ contents: String) throws {
        let flags = O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let fd = Darwin.open(url.path, contents.isEmpty ? flags : flags | O_CREAT, 0o600)
        guard fd >= 0 else {
            if contents.isEmpty && errno == ENOENT { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.close(fd) }

        // Check the opened inode before truncation, including when clearing on stop.
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else {
            throw POSIXError(.EPERM)
        }
        guard Darwin.fchmod(fd, 0o600) == 0, Darwin.ftruncate(fd, 0) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        let data = Data(contents.utf8)
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                guard written > 0 else { throw POSIXError(.EIO) }
                offset += written
            }
        }
    }

    func enable(token: String) throws {
        try write(token: token)
        defaults.set(true, forKey: Self.enabledKey)
        // Retire the old selection without opening or modifying an external file.
        defaults.removeObject(forKey: "mesquette.mcp.tokenFileBookmark")
        defaults.removeObject(forKey: "mesquette.mcp.tokenFilePath")
    }

    func write(token: String) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try writeInPlace("\(token)\n")
    }

    func clear() throws {
        try writeInPlace("")
    }

    func forget() throws {
        defaults.removeObject(forKey: Self.enabledKey)
        try clear()
    }
}

/// One opt-in, stateless Streamable HTTP endpoint per studio. All NW callbacks
/// run on .main so revoking access and applying a command are serialized.
@MainActor @Observable
final class StudioMCPServer {
    @ObservationIgnored weak var meshProbe: ViewportRenderProbe?
    @ObservationIgnored weak var metalProbe: ViewportRenderProbe?
    @ObservationIgnored weak var splats: FLiToStudio?
    @ObservationIgnored var capturingSplats = false
    @ObservationIgnored weak var coordinator: Mac3DPreviewView.Coordinator?
    private var listener: NWListener?
    @ObservationIgnored private var clients: [ObjectIdentifier: NWConnection] = [:]
    @ObservationIgnored private let tokenFile: StudioMCPTokenFile
    @ObservationIgnored private var terminateObserver: NSObjectProtocol?
    private(set) var token = ""
    private(set) var tokenFileDisplayPath: String?
    private(set) var tokenFileError: String?
    private(set) var port: UInt16?
    private(set) var failure: String?
    @ObservationIgnored weak var appModel: AppModel?
    @ObservationIgnored weak var viewModel: ContentViewModel?
    @ObservationIgnored var jobs: [UUID: [UUID]] = [:]
    @ObservationIgnored var activeJob: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored var exports: [UUID: JSON] = [:]
    @ObservationIgnored var exportTask: Task<Void, Never>?
    var sceneID = UUID()
    var newSceneStatus = "idle"
    var requestingScene: Bool { newSceneStatus == "pending" || newSceneStatus == "saving" }
    var allowExport = false
    @ObservationIgnored var editJob: (id: UUID, status: JSON, task: Task<Void, Never>)?
    @ObservationIgnored private var executing: Set<ObjectIdentifier> = []
    @ObservationIgnored var splatJobs: [UUID: JSON] = [:]
    @ObservationIgnored var activeSplatJob: UUID?
    @ObservationIgnored var imageJobs: Set<UUID> = []
    @ObservationIgnored private var buffers: [ObjectIdentifier: Data] = [:]
    var allowImageGeneration = false
    var allowGeneration = false
    var allowScreenshots = false
    var enabled: Bool { listener != nil }

    init(tokenFile: StudioMCPTokenFile = StudioMCPTokenFile()) {
        self.tokenFile = tokenFile
        self.tokenFileDisplayPath = tokenFile.displayPath
        self.terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stop()
            }
        }
    }

    isolated deinit {
        if let observer = terminateObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func start(port requestedPort: NWEndpoint.Port = 8765) {
        guard !enabled else { return }
        failure = nil
        tokenFileError = nil
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: requestedPort)
        do {
            let endpoint = try NWListener(using: parameters)
            listener = endpoint
            token = UUID().uuidString
            endpoint.stateUpdateHandler = { [weak self, weak endpoint] state in
                MainActor.assumeIsolated {
                    guard let self, let endpoint, self.listener === endpoint else { return }
                    switch state {
                    case .ready:
                        self.port = endpoint.port?.rawValue
                        self.syncTokenFile(token: self.token)
                    case .failed(let error), .waiting(let error):
                        self.failure = error.localizedDescription
                        self.stop()
                    default: break
                    }
                }
            }
            endpoint.newConnectionHandler = { [weak self, weak endpoint] connection in
                MainActor.assumeIsolated {
                    guard let self, let endpoint, self.listener === endpoint,
                          self.clients.count < 8 else { connection.cancel(); return }
                    self.accept(connection)
                }
            }
            endpoint.start(queue: .main)
        } catch { failure = error.localizedDescription }
    }

    func stop() {
        if port != nil { clearTokenFile() }
        listener?.cancel()
        listener = nil
        port = nil
        token = ""
        newSceneStatus = "idle"
        allowExport = false
        exports.removeAll()
        allowImageGeneration = false
        imageJobs.removeAll()
        editJob?.task.cancel()
        editJob = nil
        executing.removeAll()
        splatJobs.removeAll()
        activeSplatJob = nil
        buffers.removeAll()
        allowGeneration = false
        jobs.removeAll()
        activeJob = nil
        allowScreenshots = false
        for client in clients.values { client.cancel() }
        clients.removeAll()
    }

    func enableTokenFile() {
        guard port != nil, !token.isEmpty else { return }
        do {
            try tokenFile.enable(token: token)
            tokenFileDisplayPath = tokenFile.displayPath
            tokenFileError = nil
        } catch {
            tokenFileError = "Couldn’t write token file: \(error.localizedDescription)"
        }
    }

    func forgetTokenFile() {
        guard port != nil, tokenFile.hasDestination else { return }
        tokenFileDisplayPath = nil
        do {
            try tokenFile.forget()
            tokenFileError = nil
        } catch {
            tokenFileError = "Writing disabled. Couldn’t clear token file. Turn off MCP to revoke the token. \(error.localizedDescription)"
        }
    }

    private func syncTokenFile(token: String) {
        tokenFileDisplayPath = tokenFile.displayPath
        guard tokenFile.hasDestination else { return }
        do {
            try tokenFile.write(token: token)
            tokenFileError = nil
        } catch {
            tokenFileError = "Couldn’t write token file: \(error.localizedDescription)"
        }
    }

    private func clearTokenFile() {
        guard tokenFile.hasDestination else { return }
        do {
            try tokenFile.clear()
        } catch {
            tokenFileError = "Couldn’t clear token file: \(error.localizedDescription)"
        }
    }

    private func accept(_ client: NWConnection) {
        let key = ObjectIdentifier(client)
        clients[key] = client
        client.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak client] in
            guard let self, let client, !self.executing.contains(key) else { return }
            self.close(client)
        }
        // Authenticated edits can outlive the ten-second request read deadline.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self, weak client] in
            if let client { self?.close(client) }
        }
        receive(client)
    }

    private func receive(_ client: NWConnection) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 262144) { [weak self, weak client] bytes, _, done, error in
            Task { @MainActor in
                guard let self, let client, self.clients[ObjectIdentifier(client)] != nil else { return }
                guard let bytes, error == nil else { self.close(client); return }
                let key = ObjectIdentifier(client)
                self.buffers[key, default: Data()].append(bytes)
                if let (status, body) = await self.response(to: self.buffers[key] ?? Data(), clientKey: key) {
                    guard self.clients[key] != nil else { return }
                    self.buffers[key] = nil
                    let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    client.send(content: Data(header.utf8) + body, completion: .contentProcessed { [weak self, weak client] _ in
                        MainActor.assumeIsolated {
                            if let client { self?.close(client) }
                        }
                    })
                } else if done { self.close(client) }
                else { self.receive(client) }
            }
        }
    }

    private func close(_ client: NWConnection) {
        executing.remove(ObjectIdentifier(client))
        buffers[ObjectIdentifier(client)] = nil
        clients.removeValue(forKey: ObjectIdentifier(client))
        client.cancel()
    }

    // Accept a single bounded, length-delimited POST. No streaming GET or sessions.
    func response(to data: Data, clientKey: ObjectIdentifier? = nil) async -> (String, Data)? {
        let bad = ("400 Bad Request", Data())
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > 8192 ? bad : nil
        }
        guard split.lowerBound <= 8192,
              let header = String(data: data[..<split.lowerBound], encoding: .utf8) else { return bad }
        let lines = header.components(separatedBy: "\r\n")
        guard lines.first == "POST /mcp HTTP/1.1" else { return ("405 Method Not Allowed", Data()) }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return bad }
            let name = line[..<colon].lowercased()
            guard fields[name] == nil, !name.isEmpty, !name.contains(where: \.isWhitespace) else { return bad }
            fields[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let port, fields["host"] == "127.0.0.1:\(port)", fields["origin"] == nil else {
            return ("403 Forbidden", Data())
        }
        guard !token.isEmpty, fields["authorization"] == "Bearer \(token)" else { return ("401 Unauthorized", Data()) }
        let limit = allowImageGeneration ? 9 * 1024 * 1024 : 65536
        guard fields["transfer-encoding"] == nil,
              fields["content-type"]?.lowercased().split(separator: ";").first == "application/json",
              let length = Int(fields["content-length"] ?? ""), (1...limit).contains(length) else { return bad }
        let body = data[split.upperBound...]
        guard body.count >= length else { return nil }
        guard body.count == length else { return bad }
        if let clientKey { executing.insert(clientKey) }
        return await rpc(body)
    }
}

struct StudioMCPControl: View {
    @Bindable var server: StudioMCPServer
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Label(server.enabled ? "MCP on" : "MCP", systemImage: "cable.connector")
        }
        .tint(server.enabled ? Color.mqAccent : Color.secondary)
        .help("Connect a local scene director")
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Allow local MCP control", isOn: Binding(
                    get: { server.enabled },
                    set: { if $0 { server.start() } else { server.stop() } }
                ))
                Text("A client with the token can read scene geometry bounds and IDs, move the camera and edit unpinned models. Your client may send results to its provider.")
                    .font(.callout).foregroundStyle(.secondary)
                if let port = server.port {
                    Text(verbatim: "http://127.0.0.1:\(port)/mcp")
                        .monospaced().textSelection(.enabled)
                    Button("Copy session token") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(server.token, forType: .string)
                    }
                    if let path = server.tokenFileDisplayPath {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(path)
                                .font(.caption).monospaced()
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            HStack(spacing: 8) {
                                Button("Copy path") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(path, forType: .string)
                                }
                                Button("Stop writing") { server.forgetTokenFile() }
                            }
                            .controlSize(.small)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Button("Write token.txt") { server.enableTokenFile() }
                            Text("Saves the token in Mesquette’s private Application Support folder while MCP is on and clears it on stop.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let tokenFileError = server.tokenFileError {
                        Text(tokenFileError)
                            .font(.caption)
                            .foregroundStyle(Color.mqError)
                    }
                    Toggle("Allow Shap-E text generation", isOn: $server.allowGeneration)
                    Text("Clients can select Shap-E, adjust its settings and start or cancel their own text jobs. Results appear in history.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Allow image-to-3D generation", isOn: $server.allowImageGeneration)
                    Text("Clients can select and configure available image models and submit images. Model weights may download on first use.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Allow local model and scene exports", isOn: $server.allowExport)
                    Toggle("Allow viewport screenshots", isOn: $server.allowScreenshots)
                } else if let failure = server.failure {
                    Text(failure).foregroundStyle(Color.mqError)
                } else if server.enabled {
                    ProgressView().controlSize(.small)
                }
            }
            .lineLimit(nil)
            .padding()
            .frame(width: 310)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
