import AppKit
import AtlasCore

/// Performs ATLAS's tools on the Mac. Nothing here deletes, sends or runs programs.
@MainActor
final class MacToolExecutor: ToolExecutor {
    var onTimerFinished: ((String) -> Void)?

    let notes: NoteStore
    private let timers = TimerBook()
    private var timer: Timer?

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ATLAS")
        notes = NoteStore(url: base.appendingPathComponent("notes.json"))
    }

    func run(_ name: String, input: JSONValue) async -> ToolOutcome {
        switch name {
        case "uygulama_ac": return await openApp(input)
        case "muzik": return music(input)
        case "muzik_kutuphane": return library(input)
        case "ses_duzeyi": return volume(input)
        case "zamanlayici_kur": return startTimer(input)
        case "zamanlayici_durum": return .ok(timers.status())
        case "zamanlayici_iptal":
            timer?.invalidate()
            timer = nil
            return .ok(timers.cancel())
        case "not_al": return addNote(input)
        case "notlarda_ara": return searchNotes(input)
        case "dosya_bul": return await findFiles(input)
        case "dosya_goster": return show(input)
        default: return .error("Bilinmeyen araç: \(name)")
        }
    }

    // MARK: Apps

    private func appCandidates() -> [AppCandidate] {
        let fileManager = FileManager.default
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                       "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        var candidates: [AppCandidate] = []
        for folder in folders {
            guard let items = try? fileManager.contentsOfDirectory(atPath: folder) else { continue }
            for item in items where item.hasSuffix(".app") {
                let path = folder + "/" + item
                let base = String(item.dropLast(4))
                candidates.append(AppCandidate(name: base, path: path))
                var display = fileManager.displayName(atPath: path)
                if display.hasSuffix(".app") { display = String(display.dropLast(4)) }
                if display != base { candidates.append(AppCandidate(name: display, path: path)) }
            }
        }
        return candidates
    }

    private func openApp(_ input: JSONValue) async -> ToolOutcome {
        guard let name = ToolArgs.string(input, "ad") else { return .error("Hangi uygulamayı açacağım söylenmedi.") }
        guard let app = AppMatcher.best(name, among: appCandidates()) else {
            return .error("\"\(name)\" adında bir uygulama bulamadım.")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: configuration)
            return .ok("\(app.name) açıldı.")
        } catch {
            return .error("\(app.name) açılamadı.")
        }
    }

    // MARK: Music and volume

    private func music(_ input: JSONValue) -> ToolOutcome {
        guard let action = ToolArgs.string(input, "islem") else { return .error("Müzik için ne yapacağım söylenmedi.") }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let usesSpotify = running.contains("com.spotify.client")
        let app = usesSpotify ? "Spotify" : "Music"
        let shown = usesSpotify ? "Spotify" : "Müzik"
        if !usesSpotify && !running.contains("com.apple.Music") && action != "cal" {
            return .error("Spotify ya da Müzik uygulaması açık değil.")
        }
        let nowPlaying = "if player state is playing then return (name of current track) & \" — \" & (artist of current track)\nreturn \"\""

        switch action {
        case "cal":
            if let playlist = ToolArgs.string(input, "playlist") {
                return playPlaylist(playlist, nowPlaying: nowPlaying)
            }
            if let query = ToolArgs.string(input, "sorgu") {
                return playQuery(query, app: app, shown: shown, nowPlaying: nowPlaying)
            }
            // "play" does nothing when nothing is queued, so fall back to a random library song and verify.
            let fallback = usesSpotify ? "" : "if player state is not playing then\ntry\nplay (some track of library playlist 1)\nend try\ndelay 1\nend if\n"
            let script = "tell application \"\(app)\"\nplay\ndelay 1\n\(fallback)\(nowPlaying)\nend tell"
            switch appleScript(script, app: shown) {
            case .success(let track) where !track.isEmpty: return .ok("Çalıyor: \(track)")
            case .success: return .error("\(shown) çalmaya başlamadı. Kütüphanende şarkı olmayabilir; \(shown) uygulamasında bir şarkı ya da liste seçip tekrar dene.")
            case .failure(let message): return .error(message)
            }
        case "calan":
            switch appleScript("tell application \"\(app)\"\n\(nowPlaying)\nend tell", app: shown) {
            case .success(let text): return .ok(text.isEmpty ? "Şu an bir şey çalmıyor." : "Şu an çalan: \(text)")
            case .failure(let message): return .error(message)
            }
        case "duraklat", "sonraki", "onceki":
            let command = ["duraklat": "pause", "sonraki": "next track", "onceki": "previous track"][action]!
            let script = "tell application \"\(app)\"\n\(command)\ndelay 0.5\n\(nowPlaying)\nend tell"
            switch appleScript(script, app: shown) {
            case .success(let track):
                if action == "duraklat" { return .ok("\(shown) duraklatıldı.") }
                return track.isEmpty ? .error("Şarkı değişti ama şu an bir şey çalmıyor.") : .ok("Çalıyor: \(track)")
            case .failure(let message): return .error(message)
            }
        default:
            return .error("Bilinmeyen müzik işlemi: \(action)")
        }
    }

    private func playPlaylist(_ name: String, nowPlaying: String) -> ToolOutcome {
        let script = """
        tell application "Music"
        set matches to (every user playlist whose name contains \(ToolArgs.appleScriptString(name)))
        if matches is {} then return "YOK"
        play item 1 of matches
        delay 1
        \(nowPlaying)
        end tell
        """
        switch appleScript(script, app: "Müzik") {
        case .success("YOK"): return .error("\"\(name)\" adında bir playlist bulamadım.")
        case .success(let track) where !track.isEmpty: return .ok("\"\(name)\" playlist'i çalıyor: \(track)")
        case .success: return .error("\"\(name)\" playlist'i bulundu ama çalmaya başlamadı; boş olabilir.")
        case .failure(let message): return .error(message)
        }
    }

    private func library(_ input: JSONValue) -> ToolOutcome {
        guard let content = ToolArgs.string(input, "icerik") else { return .error("Ne listeleyeceğim söylenmedi.") }
        let body: String
        if content == "playlistler" {
            body = "set found to name of every user playlist"
        } else if let genre = ToolArgs.string(input, "tarz") {
            body = "set found to artist of (every track of library playlist 1 whose genre contains \(ToolArgs.appleScriptString(genre)))"
        } else {
            body = "set found to artist of every track of library playlist 1"
        }
        let script = "tell application \"Music\"\n\(body)\nset AppleScript's text item delimiters to linefeed\nreturn found as text\nend tell"
        switch appleScript(script, app: "Müzik") {
        case .failure(let message):
            return .error(message)
        case .success(let text):
            var seen = Set<String>()
            let names = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            guard !names.isEmpty else {
                return .ok(content == "playlistler" ? "Müzik'te hiç playlist yok." : "Kütüphanede bu türde sanatçı bulamadım.")
            }
            let shown = names.prefix(40).joined(separator: ", ")
            let more = names.count > 40 ? " (toplam \(names.count), ilk 40'ı)" : ""
            return .ok((content == "playlistler" ? "Playlist'ler" : "Sanatçılar") + more + ": " + shown)
        }
    }

    private func playQuery(_ query: String, app: String, shown: String, nowPlaying: String) -> ToolOutcome {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        if app == "Music" {
            let script = """
            tell application "Music"
            set found to (search library playlist 1 for \(ToolArgs.appleScriptString(query)))
            if found is {} then return ""
            play item 1 of found
            delay 1
            \(nowPlaying)
            end tell
            """
            switch appleScript(script, app: shown) {
            case .success(let track) where !track.isEmpty:
                return .ok("Çalıyor: \(track)")
            case .success:
                if let url = URL(string: "music://music.apple.com/search?term=\(encoded)") { NSWorkspace.shared.open(url) }
                return .ok("\"\(query)\" kütüphanende yok. Müzik uygulamasında Apple Music aramasını açtım; oradan seçip çalabilirsin.")
            case .failure(let message):
                return .error(message)
            }
        }
        if let url = URL(string: "spotify:search:\(encoded)") { NSWorkspace.shared.open(url) }
        return .ok("Spotify'da \"\(query)\" aramasını açtım; oradan seçip çalabilirsin.")
    }

    private func volume(_ input: JSONValue) -> ToolOutcome {
        guard let percent = ToolArgs.int(input, "yuzde", range: 0...100) else { return .error("Ses düzeyi 0 ile 100 arasında olmalı.") }
        switch appleScript("set volume output volume \(percent)", app: "Ses") {
        case .success: return .ok("Ses düzeyi yüzde \(percent) yapıldı.")
        case .failure(let message): return .error(message)
        }
    }

    private enum ScriptResult { case success(String), failure(String) }

    private func appleScript(_ source: String, app: String) -> ScriptResult {
        var error: NSDictionary?
        let output = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            if (error[NSAppleScript.errorNumber] as? Int) == -1743 {
                return .failure("Mac izin vermedi. Sistem Ayarları → Gizlilik ve Güvenlik → Otomasyon bölümünde ATLAS için \(app) iznini aç.")
            }
            return .failure("\(app) komutu çalışmadı: \(error[NSAppleScript.errorMessage] as? String ?? "bilinmeyen hata")")
        }
        return .success(output?.stringValue ?? "")
    }

    // MARK: Timer

    private func startTimer(_ input: JSONValue) -> ToolOutcome {
        guard let minutes = ToolArgs.int(input, "dakika", range: 1...240) else { return .error("Süre 1 ile 240 dakika arasında olmalı.") }
        let message = timers.start(minutes: minutes, label: ToolArgs.string(input, "etiket"))
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.timerFired() }
        }
        return .ok(message)
    }

    private func timerFired() {
        let label = timers.label
        timers.finish()
        timer = nil
        onTimerFinished?(label.map { "Süre doldu: \($0)." } ?? "Süre doldu.")
    }

    // MARK: Notes

    private func addNote(_ input: JSONValue) -> ToolOutcome {
        guard let text = ToolArgs.string(input, "metin") else { return .error("Not boş olamaz.") }
        do {
            try notes.add(text)
            return .ok("Not kaydedildi: \(text)")
        } catch {
            return .error("Not kaydedilemedi.")
        }
    }

    private func searchNotes(_ input: JSONValue) -> ToolOutcome {
        let query = ToolArgs.string(input, "sorgu")
        let found = notes.search(query)
        guard !found.isEmpty else { return .ok(query == nil ? "Henüz not yok." : "\"\(query!)\" geçen bir not bulamadım.") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.dateFormat = "d MMM"
        return .ok(found.map { "• \($0.text) (\(formatter.string(from: $0.createdAt)))" }.joined(separator: "\n"))
    }

    // MARK: Files

    private func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    private func findFiles(_ input: JSONValue) async -> ToolOutcome {
        guard let query = ToolArgs.string(input, "sorgu") else { return .error("Ne arayacağım söylenmedi.") }
        let home = NSHomeDirectory()
        let paths: [String] = await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
            process.arguments = ["-onlyin", home, "-name", query]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return [] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        }.value

        let fileManager = FileManager.default
        let dated: [(String, Date)] = paths
            .filter { !$0.contains("/Library/") && !$0.contains("/.") }
            .prefix(500)
            .compactMap { path in
                guard let date = (try? fileManager.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return nil }
                return (path, date)
            }
        let newest = dated.sorted { $0.1 > $1.1 }.prefix(10).map { abbreviate($0.0) }
        return newest.isEmpty ? .ok("\"\(query)\" adında bir dosya bulamadım.") : .ok(newest.joined(separator: "\n"))
    }

    private func show(_ input: JSONValue) -> ToolOutcome {
        guard let raw = ToolArgs.string(input, "yol") else { return .error("Hangi dosya olduğu söylenmedi.") }
        let path = NSString(string: raw).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return .error("Bu dosya bulunamadı: \(raw)")
        }
        let url = URL(fileURLWithPath: path)
        let shown = abbreviate(path)
        let wantsOpen = ToolArgs.bool(input, "ac") ?? false
        let executable = !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: path)

        if wantsOpen, !isDirectory.boolValue, FileSafety.mayOpen(path: path, isExecutable: executable) {
            return NSWorkspace.shared.open(url) ? .ok("Dosya açıldı: \(shown)") : .error("Dosya açılamadı: \(shown)")
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        if wantsOpen && !isDirectory.boolValue {
            return .ok("Bu bir program ya da betik olduğu için çalıştırmadım, Finder'da gösterdim: \(shown)")
        }
        return .ok("Finder'da gösterdim: \(shown)")
    }
}
