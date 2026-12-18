import Foundation

/// Runs a bundled setup script and reports its last output line and its result.
@MainActor
final class ScriptRunner {
    var onLine: ((String) -> Void)?
    var onFinish: ((Bool, String) -> Void)?
    private var process: Process?
    private var lastLine = ""

    var isRunning: Bool { process != nil }

    func run(script: URL, arguments: [String]) -> Bool {
        guard process == nil else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard let line = lines.last else { return }
            Task { @MainActor in
                self?.lastLine = line
                self?.onLine?(line)
            }
        }
        process.terminationHandler = { [weak self] finished in
            let ok = finished.terminationStatus == 0
            Task { @MainActor in
                pipe.fileHandleForReading.readabilityHandler = nil
                guard let self else { return }
                self.process = nil
                self.onFinish?(ok, self.lastLine)
            }
        }
        do { try process.run() } catch { return false }
        self.process = process
        lastLine = ""
        return true
    }
}
