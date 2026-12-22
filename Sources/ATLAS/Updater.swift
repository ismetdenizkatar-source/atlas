import AppKit
import AtlasCore

/// Finds a newer ATLAS on GitHub Releases, asks, then replaces the app and relaunches it.
@MainActor
final class Updater {
    var onInfo: ((String) -> Void)?
    private var timer: Timer?
    private var busy = false
    private(set) var status = "bu oturumda henüz denetlenmedi"

    var currentBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }

    func start() {
        Task { await check(userInitiated: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.check(userInitiated: false) }
        }
    }

    func check(userInitiated: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }

        var request = URLRequest(url: UpdateCheck.latestURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = UpdateCheck.parse(data) else {
            status = "denetlenemedi"
            if userInitiated { onInfo?("Güncellemeleri şu an denetleyemedim. İnternet bağlantını kontrol edip biraz sonra tekrar dene.") }
            return
        }
        guard UpdateCheck.isNewer(release, than: currentBuild) else {
            status = "güncel"
            if userInitiated { onInfo?("ATLAS güncel ✓") }
            return
        }

        status = "yeni sürüm var: " + release.title
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Yeni ATLAS hazır"
        alert.informativeText = "\(release.title)\n\nŞimdi güncelleyeyim mi? ATLAS kapanıp yeni sürümle yeniden açılacak."
        alert.addButton(withTitle: "Güncelle")
        alert.addButton(withTitle: "Sonra")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        await install(release)
    }

    private func install(_ release: UpdateCheck.Release) async {
        let current = Bundle.main.bundleURL
        let parent = current.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            onInfo?("ATLAS'ın bulunduğu klasöre yazamıyorum (\(parent.path)). ATLAS'ı Uygulamalar klasörüne taşıyıp tekrar dene.")
            return
        }
        onInfo?("Güncelleme indiriliyor…")

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-update-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let (downloaded, response) = try await URLSession.shared.download(from: release.zipURL)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let zip = work.appendingPathComponent("ATLAS.zip")
            try FileManager.default.moveItem(at: downloaded, to: zip)

            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-x", "-k", zip.path, work.path]
            try unzip.run()
            unzip.waitUntilExit()
            let fresh = work.appendingPathComponent("ATLAS.app")
            guard unzip.terminationStatus == 0,
                  Bundle(url: fresh)?.bundleIdentifier == AtlasInfo.bundleID else {
                onInfo?("İndirilen güncelleme doğrulanamadı, kurmadım. Mevcut ATLAS olduğu gibi duruyor.")
                return
            }

            // After ATLAS quits: swap the bundle and reopen it.
            let script = """
            while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
            rm -rf "$2.old" && mv "$2" "$2.old" && mv "$1" "$2" && rm -rf "$2.old"
            open "$2"
            """
            let swap = Process()
            swap.executableURL = URL(fileURLWithPath: "/bin/sh")
            swap.arguments = ["-c", script, "atlas-update", fresh.path, current.path]
            try swap.run()
            NSApp.terminate(nil)
        } catch {
            onInfo?("Güncelleme indirilemedi. Biraz sonra menüden \"Güncellemeleri Denetle…\" ile tekrar dene.")
        }
    }
}
