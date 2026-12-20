import AppKit
import AtlasCore

/// stdio transport: starts the server process and exchanges one JSON message per line.
@MainActor
final class ProcessLineTransport: MCPLineTransport {
    let lines: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    init(config: MCPServerConfig) throws {
        (lines, continuation) = AsyncStream.makeStream(of: String.self)
        signal(SIGPIPE, SIG_IGN) // a server that exits must not take ATLAS down with it
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [config.command] + config.args
        var environment = ProcessInfo.processInfo.environment
        // Apps opened from Finder get a minimal PATH; npx and uvx usually live here.
        let paths = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        environment["PATH"] = (paths + [environment["PATH"] ?? ""]).joined(separator: ":")
        for (key, value) in config.env { environment[key] = value }
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let sink = continuation
        let buffer = LineBuffer()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                sink.finish()
                return
            }
            for line in buffer.append(data) { sink.yield(line) }
        }
        process.terminationHandler = { _ in sink.finish() }
        try process.run()
    }

    func send(_ line: String) throws {
        guard process.isRunning else { throw MCPError.closed }
        try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    func close() {
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
        continuation.finish()
    }
}

/// Splits a byte stream into lines; called serially from the pipe's reader.
private final class LineBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()

    func append(_ chunk: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        data.append(chunk)
        var lines: [String] = []
        while let newline = data.firstIndex(of: 0x0A) {
            let line = String(decoding: data[data.startIndex..<newline], as: UTF8.self)
            data.removeSubrange(data.startIndex...newline)
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(line) }
        }
        if data.count > 8_000_000 { data.removeAll() } // a runaway server must not fill memory
        return lines
    }
}

/// The MCP servers listed in mcp.json, their tools as Claude sees them, and calls into them.
@MainActor
final class MCPManager {
    static let maxTools = 40
    private var clients: [String: MCPClient] = [:]
    private(set) var definitions: [JSONValue] = []
    private(set) var status = "MCP sunucusu eklenmemiş."
    var onStatus: ((String) -> Void)?

    static var configURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ATLAS/mcp.json")
    }

    /// Creates the file with an empty, commented template the first time.
    func ensureConfigFile() -> URL {
        let url = Self.configURL
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? MCPConfig.template.write(to: url, atomically: true, encoding: .utf8)
        }
        return url
    }

    func reload() async {
        stopAll()
        guard let data = try? Data(contentsOf: Self.configURL) else {
            report("MCP sunucusu eklenmemiş.")
            return
        }
        let servers = MCPConfig.parse(data)
        guard !servers.isEmpty else {
            report("MCP sunucusu eklenmemiş.")
            return
        }
        report("MCP sunucularına bağlanıyorum…")
        var offered: [JSONValue] = []
        var lines: [String] = []
        for server in servers {
            var transport: ProcessLineTransport?
            do {
                let pipe = try ProcessLineTransport(config: server)
                transport = pipe
                let client = MCPClient(transport: pipe)
                try await client.start()
                let tools = try await client.listTools()
                clients[server.name] = client
                let definitions = tools.compactMap { MCPCatalog.definition(server: server.name, tool: $0) }
                offered += definitions
                let hidden = tools.count - definitions.count
                lines.append("\(server.name): \(definitions.count) araç" + (hidden > 0 ? " (\(hidden) araç güvenlik nedeniyle sunulmuyor)" : ""))
            } catch {
                transport?.close()
                lines.append("\(server.name): bağlanamadı. Komutun (\(server.command)) kurulu olduğunu kontrol et.")
            }
        }
        definitions = Array(offered.prefix(Self.maxTools))
        if offered.count > Self.maxTools { lines.append("En fazla \(Self.maxTools) araç sunulur; fazlası atlandı.") }
        report(lines.joined(separator: "\n"))
    }

    func call(_ name: String, input: JSONValue) async -> ToolOutcome {
        guard let target = MCPToolName.parse(name), let client = clients[target.server] else {
            return .error("Bu MCP sunucusu bağlı değil. Ayarlar → MCP → Yeniden Bağlan ile tekrar dene.")
        }
        guard !MCPCatalog.isForbidden(target.tool) else { return .error("Bu tür araçlar ATLAS'ta kullanılamaz.") }
        do {
            return try await client.call(target.tool, arguments: input)
        } catch MCPError.timeout {
            return .error("MCP aracı zamanında yanıt vermedi.")
        } catch MCPError.server(let message) {
            return .error("MCP aracı hata verdi: " + String(message.prefix(300)))
        } catch {
            return .error("MCP sunucusuyla bağlantı koptu. Ayarlar → MCP → Yeniden Bağlan ile tekrar dene.")
        }
    }

    func stopAll() {
        for client in clients.values { client.stop() }
        clients.removeAll()
        definitions = []
    }

    private func report(_ text: String) {
        status = text
        onStatus?(text)
    }
}
