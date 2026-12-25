import AVFoundation
import AppKit
import ApplicationServices
import AtlasCore

/// Real values for the "Performans" page. Anything that was not measured says so.
@MainActor
enum HealthReport {
    static func permissions() -> [(name: String, state: String, pane: String)] {
        let microphone: String
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphone = "açık ✓"
        case .notDetermined: microphone = "henüz sorulmadı"
        default: microphone = "kapalı"
        }
        let camera: String
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: camera = "açık ✓"
        case .notDetermined: camera = "henüz sorulmadı"
        default: camera = "kapalı"
        }
        return [
            ("Mikrofon", microphone, "Privacy_Microphone"),
            ("Kamera (yalnızca AirDeck)", camera, "Privacy_Camera"),
            ("Erişilebilirlik", AXIsProcessTrusted() ? "açık ✓" : "kapalı", "Privacy_Accessibility"),
            ("Ekran Kaydı", CGPreflightScreenCaptureAccess() ? "açık ✓" : "kapalı", "Privacy_ScreenCapture"),
            ("Otomasyon (Müzik, Brave, Spotify)", "macOS bunu önceden bildirmez, ilk kullanımda sorar", "Privacy_Automation"),
        ]
    }

    static func text(settings: Settings, voice: VoiceController, conversation: Conversation?, tools: MacToolExecutor, updateStatus: String) -> String {
        func ms(_ value: Double?) -> String { value.map { "\(Int($0)) ms" } ?? "ölçülmedi" }
        let server = voice.whisper.processID
        let own = usage([ProcessInfo.processInfo.processIdentifier])
        let whisper = server.flatMap { usage([$0]) }
        func show(_ value: (cpu: Double, megabytes: Int)?) -> String {
            value.map { "işlemci %\(Int($0.cpu.rounded())), bellek \($0.megabytes) MB" } ?? "okunamadı"
        }
        var lines = [
            "ATLAS: " + show(own),
            "Whisper: " + (voice.whisper.isInstalled ? (server == nil ? "kurulu, çalışmıyor" : settings.whisperModel.displayName + ", " + show(whisper)) : "kurulu değil"),
            "Uyandırma: " + (voice.whisper.wakeModelEnabled ? "“Hey Atlas” modeli" : "Whisper ile “Atlas”"),
            "Konuşma sesi: " + (settings.cloudVoice ? "Google Achird. " + voice.speaker.meter.summary : "Mac'teki ses"),
            "Ses profili: " + (voice.voiceProfile.exists ? (settings.checksSpeaker ? "açık" : (settings.guestMode ? "misafir modunda, kapalı" : "var, kullanılmıyor")) : "yok"),
            "Mikrofon seviyesi: %\(Int(voice.microphoneLevel * 100))",
            "Claude: " + (conversation == nil ? "anahtar yok" : "bağlı, \(conversation!.isWaiting ? "yanıt bekleniyor" : "boşta")"),
            "Ollama: kullanılmıyor",
            "Son ses tanıma: " + ms(voice.lastDecodeMs),
            "Son model yanıtı: " + ms(voice.lastModelMs),
            "Konuşurken bölme: " + voice.bargeReport,
            "Son başarısız işlemler: " + (conversation.map { Diagnostics.failures($0.failures) } ?? "yok"),
            "Son çökme: " + lastCrash(),
            "Güncelleme: " + updateStatus,
        ]
        let services = tools.mcp.status
        if !services.isEmpty { lines.append("Bağlı servisler: " + services) }
        return lines.joined(separator: "\n")
    }

    private static func usage(_ pids: [Int32]) -> (cpu: Double, megabytes: Int)? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-o", "%cpu=,rss=", "-p", pids.map(String.init).joined(separator: ",")]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Diagnostics.usage(psOutput: String(decoding: data, as: UTF8.self))
    }

    /// Date and technical reason of the newest macOS crash report for ATLAS. It is shown here, never sent.
    private static func lastCrash() -> String {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return "okunamadı" }
        let reports = files.filter { $0.lastPathComponent.hasPrefix("ATLAS") && $0.pathExtension == "ips" }
            .compactMap { file -> (URL, Date)? in
                (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { (file, $0) }
            }
            .sorted { $0.1 > $1.1 }
        guard let (file, last) = reports.first else { return "kayıt yok" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.dateFormat = "d MMMM HH.mm"
        func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
        let older = reports.dropFirst().prefix(2).map { "\nönceki: " + formatter.string(from: $0.1) + " · " + (CrashSummary.line(text($0.0)) ?? "okunamadı") }
        return formatter.string(from: last) + " (toplam \(reports.count))"
            + (CrashSummary.parse(text(file)).map { "\n" + $0 } ?? "") + older.joined()
    }
}
