#if os(macOS)
import AppKit
import Darwin
import Network
import SwiftUI
import UniformTypeIdentifiers

/// Persists an opt-in, user-selected token file via an app-scoped security bookmark
/// and writes/truncates in place with `0600` permissions so file-level bookmarks keep working.
final class StudioMCPTokenFile {
    private static let bookmarkKey = "mesquette.mcp.tokenFileBookmark"
    private static let pathKey = "mesquette.mcp.tokenFilePath"

    private let defaults: UserDefaults
    private var directURL: URL?

    init(defaults: UserDefaults = .standard, directURL: URL? = nil) {
        self.defaults = defaults
        self.directURL = directURL
    }

    var hasDestination: Bool {
        directURL != nil || defaults.data(forKey: Self.bookmarkKey) != nil
    }

    var displayPath: String? {
        if let directURL { return (directURL.path as NSString).abbreviatingWithTildeInPath }
        return defaults.string(forKey: Self.pathKey).map { ($0 as NSString).abbreviatingWithTildeInPath }
    }

    static func writeInPlace(_ contents: String, to url: URL) throws {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.close(fd) }

        guard Darwin.fchmod(fd, 0o600) == 0 else {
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
                offset += written
            }
        }
    }

    static func clearInPlace(at url: URL) throws {
        try writeInPlace("", to: url)
    }

    func configure(url: URL, activeToken: String?) throws {
        // File must exist on disk before creating a security-scoped bookmark.
        try Self.writeInPlace(activeToken.map { "\($0)\n" } ?? "", to: url)
        let data = try url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        directURL = nil
        defaults.set(data, forKey: Self.bookmarkKey)
        defaults.set(url.path, forKey: Self.pathKey)
    }

    private func withResolvedURL(_ body: (URL) throws -> Void) throws {
        if let directURL {
            try body(directURL)
            return
        }
        guard let data = defaults.data(forKey: Self.bookmarkKey) else { return }
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: data,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        try body(url)
        if isStale {
            // Best-effort refresh for stale bookmark; next start retries if needed.
            if let refreshed = try? url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                defaults.set(refreshed, forKey: Self.bookmarkKey)
                defaults.set(url.path, forKey: Self.pathKey)
            }
        }
    }

    func write(token: String) throws {
        try withResolvedURL { try Self.writeInPlace("\(token)\n", to: $0) }
    }

    func clear() throws {
        try withResolvedURL { try Self.clearInPlace(at: $0) }
    }

    func forget() {
        // Clearing before forgetting an already-removed or inaccessible file is disposable.
        try? clear()
        directURL = nil
        defaults.removeObject(forKey: Self.bookmarkKey)
        defaults.removeObject(forKey: Self.pathKey)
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

    func configureTokenFile(at url: URL) {
        do {
            let active = (port != nil && !token.isEmpty) ? token : nil
            try tokenFile.configure(url: url, activeToken: active)
            tokenFileDisplayPath = tokenFile.displayPath
            tokenFileError = nil
        } catch {
            tokenFileError = "Couldn’t write token file: \(error.localizedDescription)"
        }
    }

    func forgetTokenFile() {
        tokenFile.forget()
        tokenFileDisplayPath = nil
        tokenFileError = nil
    }

    private func syncTokenFile(token: String) {
        guard tokenFile.hasDestination else { return }
        do {
            try tokenFile.write(token: token)
            tokenFileDisplayPath = tokenFile.displayPath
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
                                Button("Change file…") { pickTokenFile() }
                                Button("Stop writing") { server.forgetTokenFile() }
                            }
                            .controlSize(.small)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Button("Write token.txt…") { pickTokenFile() }
                            Text("Writes the session token to a file you choose (0600) while MCP is on and clears it on stop.")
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

    private func pickTokenFile() {
        let panel = NSSavePanel()
        panel.title = "Choose MCP Token File"
        panel.message = "Mesquette writes the active session token here while local MCP control is on and clears it on stop."
        panel.nameFieldStringValue = "token.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            server.configureTokenFile(at: url)
        }
    }
}
#endif
