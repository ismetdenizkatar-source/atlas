import AVFoundation
import AppKit
import AtlasCore

/// Plays internet radio inside ATLAS: finds a station, skips streams that do not start, and turns itself down while someone talks.
@MainActor
final class RadioCenter: NSObject {
    let shelf = RadioShelf(defaults: .standard)
    /// The radio started or stopped.
    var onChange: ((Bool) -> Void)?
    /// Something to tell that nobody asked for, such as a stream that broke.
    var onNews: ((String) -> Void)?
    /// Music and videos make room.
    var silenceOthers: (() async -> Void)?
    private(set) var current: RadioStation?
    private let directory = RadioDirectory(transport: URLSessionTransport())
    private var player: AVPlayer?
    private let titles = StreamTitle()
    private var queue: [RadioStation] = []
    private var place = 0
    /// The kind the running list was asked for.
    private var kind: RadioGenre?
    private var ducked = false
    private var watch: Timer?
    private var silentChecks = 0
    private var reloads = 0
    private var turn = 0

    var isPlaying: Bool { current != nil }

    // MARK: Commands

    func reply(to text: String) async -> String? {
        guard let command = RadioCommand.parse(text, active: isPlaying) else { return nil }
        return await run(command).text
    }

    func run(_ command: RadioCommand) async -> ToolOutcome {
        switch command {
        case .stop: return .ok(stop() ? "Radyoyu kapattım." : "Radyo zaten kapalı.")
        case .resume:
            if let last = shelf.last ?? shelf.favorites.first {
                let others = shelf.favorites.filter { $0.url != last.url }
                return await play([last] + others, single: false)
            }
            return await open(await directory.popular(), missing: "Rehberde açabileceğim bir radyo bulamadım.")
        case .genre(let genre):
            // Without the directory the remembered station can still play.
            let list = shelf.order(await directory.genre(genre) ?? [], for: genre)
            guard !list.isEmpty else { return .error("Şu an açabileceğim bir \(genre.title) radyosu bulamadım.") }
            let result = await play(list, single: false)
            if !result.isError, let current { kind = genre; shelf.remember(current, for: genre) }
            return result
        case .station(let name):
            if let own = shelf.favorites.first(where: { WakeNames.same($0.name, name) }) { return await play([own], single: true) }
            guard let found = await directory.find(name) else { return Self.unreachable }
            guard !found.isEmpty else { return .error("“\(name)” adında bir radyo bulamadım.") }
            return await play(found, single: true)
        case .next, .previous:
            guard queue.count > 1 else { return .error("Sırada başka radyo yok. “Haber radyosu aç” gibi bir tür söyleyebilirsin.") }
            let step = command == .next ? 1 : queue.count - 1
            let order = (0..<queue.count).map { queue[(place + step + (command == .next ? $0 : queue.count - $0)) % queue.count] }
            let same = kind
            let result = await play(order, single: false, keepQueue: true)
            // Going on to another channel makes that one the usual one.
            if !result.isError, let same, let current { kind = same; shelf.remember(current, for: same) }
            return result
        case .playing:
            guard let current else { return .ok("Şu an radyo çalmıyor.") }
            return .ok(titles.text.map { "\(current.name). Yayında: \($0)" } ?? "\(current.name) çalıyor. Bu yayın şarkı adını göndermiyor.")
        case .favorite: return current.map { .ok(shelf.add($0)) } ?? .error("Önce bir radyo aç, sonra ekleyeyim.")
        case .unfavorite: return current.map { .ok(shelf.remove($0)) } ?? .error("Önce çıkarmak istediğin radyoyu aç.")
        case .favorites:
            return .ok(shelf.favorites.isEmpty ? "Henüz favori radyon yok. Bir radyo açıkken “bu radyoyu favorilere ekle” de."
                : "Favori radyoların: " + shelf.favorites.map(\.name).joined(separator: ", ") + ".")
        }
    }

    private static let unreachable = ToolOutcome.error("Radyo rehberine ulaşamadım. İnternet bağlantını kontrol et.")

    private func open(_ list: [RadioStation]?, missing: String) async -> ToolOutcome {
        guard let list else { return Self.unreachable }
        guard !list.isEmpty else { return .error(missing) }
        return await play(list, single: false)
    }

    // MARK: AirDeck lists

    func news() async -> [RadioStation]? { await directory.genre(RadioCommand.newsGenre) }
    func popular() async -> [RadioStation]? { await directory.popular() }
    func play(_ row: Int, of list: [RadioStation]) async -> ToolOutcome {
        guard list.indices.contains(row) else { return .error("Bu radyo listede yok.") }
        return await play([list[row]], single: true, queue: list, place: row)
    }

    // MARK: Playing

    /// Tries the stations in turn until one is really heard. `single`: they are all streams of what the user named.
    private func play(_ list: [RadioStation], single: Bool, keepQueue: Bool = false, queue chosen: [RadioStation]? = nil, place row: Int = 0) async -> ToolOutcome {
        turn += 1
        let mine = turn
        kind = nil
        await silenceOthers?()
        guard mine == turn, !Task.isCancelled else { return .error("İptal edildi.") }
        var skipped = 0
        for station in list.prefix(5) {
            guard let started = await start(station, mine) else { return .error("İptal edildi.") }
            guard started else { skipped += 1; continue }
            if let chosen { queue = chosen; place = row }
            else if keepQueue { place = queue.firstIndex(of: station) ?? 0 }
            else { queue = list; place = list.firstIndex(of: station) ?? 0 }
            shelf.last = station
            Task { await directory.played(station) }
            return .ok("Çalıyor: \(station.name)" + (skipped > 0 && !single ? ". Açılmayan \(skipped) yayını atladım" : ""))
        }
        _ = stop()
        return .error(list.count == 1 ? "\(list[0].name) şu an açılmıyor." : "Denediğim yayınların hiçbiri açılmadı.")
    }

    /// true: heard, false: did not start in time, nil: something else was asked for meanwhile.
    private func start(_ station: RadioStation, _ mine: Int) async -> Bool? {
        guard let url = URL(string: station.url) else { return false }
        tearDown()
        let item = AVPlayerItem(url: url)
        item.add(titles.output())
        let player = AVPlayer(playerItem: item)
        player.volume = ducked ? 0.15 : 1
        self.player = player
        player.play()
        for _ in 0..<80 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard mine == turn, !Task.isCancelled else {
                if mine == turn { _ = stop() }
                return nil
            }
            if item.status == .failed { break }
            if player.timeControlStatus == .playing, item.currentTime().seconds > 0.2 {
                current = station
                reloads = 0
                watchStream()
                onChange?(true)
                return true
            }
        }
        tearDown()
        return false
    }

    private func tearDown() {
        watch?.invalidate()
        watch = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        titles.text = nil
    }

    @discardableResult
    func stop() -> Bool {
        turn += 1
        let was = current != nil
        tearDown()
        current = nil
        if was { onChange?(false) }
        return was
    }

    func duck(_ lower: Bool) {
        ducked = lower
        player?.volume = lower ? 0.15 : 1
    }

    /// A stream can stop for a moment or for good. Try once more, then say so instead of staying silent.
    private func watchStream() {
        silentChecks = 0
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkStream() }
        }
    }

    private func checkStream() {
        guard let player, let station = current else { return }
        if player.timeControlStatus == .playing, player.currentItem?.status == .readyToPlay { silentChecks = 0; return }
        silentChecks += 1
        guard silentChecks >= 3 else { return }
        reloads += 1
        guard reloads <= 2 else {
            stop()
            onNews?("\(station.name) yayını kesildi, radyoyu kapattım.")
            return
        }
        silentChecks = 0
        if let url = URL(string: station.url) {
            let item = AVPlayerItem(url: url)
            item.add(titles.output())
            player.replaceCurrentItem(with: item)
            player.play()
        }
    }
}

/// The song title some stations send along with the sound.
private final class StreamTitle: NSObject, AVPlayerItemMetadataOutputPushDelegate {
    var text: String?

    func output() -> AVPlayerItemMetadataOutput {
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        output.setDelegate(self, queue: .main)
        return output
    }

    func metadataOutput(_ output: AVPlayerItemMetadataOutput, didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup], from track: AVPlayerItemTrack?) {
        guard let item = groups.last?.items.first(where: { $0.commonKey == .commonKeyTitle || $0.identifier?.rawValue.contains("StreamTitle") == true }) else { return }
        Task { @MainActor [weak self] in
            let title = ((try? await item.load(.stringValue)) ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self?.text = title.count > 2 ? String(title.prefix(120)) : nil
        }
    }
}
