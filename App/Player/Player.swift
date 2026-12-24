import AVFoundation
import MediaPlayer
import Observation
import StashKit

/// Plays the queue through AVAudioEngine, so the equalizer and tuning can sit in the chain later, as on Android.
/// The next song is handed over a few seconds early, so songs of one format run together without a gap.
@MainActor @Observable
final class Player {
    private(set) var queue = PlayQueue()
    private(set) var isPlaying = false
    private(set) var position = 0.0
    private(set) var duration = 0.0

    var current: Track? { queue.current?.track }

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let node = AVAudioPlayerNode()
    @ObservationIgnored private var sounding: Sounding?
    @ObservationIgnored private var handedOver: (id: UUID, file: AVAudioFile)?
    /// Raised whenever what was scheduled is thrown away: the ends it reports no longer count.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// What was last written, so a queue is only written when it changed.
    @ObservationIgnored private var keptQueue: SavedQueue?
    @ObservationIgnored private var keptPosition = 0.0

    /// The song in the engine: where in the file it began, and which of the node's own samples that was.
    private struct Sounding { let file: AVAudioFile; let start: AVAudioFramePosition; let nodeStart: AVAudioFramePosition }

    init(library: Library) {
        self.library = library
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: nil)
        listen()
        takeRemoteCommands()
        restore()
    }

    // MARK: Between launches

    private struct KeptPosition: Codable { let seconds: Double }
    private var queueFile: URL { library.folder.appending(path: "queue.json") }
    private var positionFile: URL { library.folder.appending(path: "position.json") }

    /// The last queue, on its song and place, paused.
    func restore() {
        guard current == nil, let data = try? Data(contentsOf: queueFile), let saved = try? JSONDecoder().decode(SavedQueue.self, from: data),
              let (found, keptSong) = PlayQueue.restored(saved, from: library.tracks) else { return }
        queue = found
        keptQueue = saved
        let kept = (try? Data(contentsOf: positionFile)).flatMap { try? JSONDecoder().decode(KeptPosition.self, from: $0) }
        load(at: keptSong ? kept?.seconds ?? 0 : 0, playing: false)
    }

    private func keepQueue() {
        let saved = queue.saved
        guard saved != keptQueue else { return }
        keptQueue = saved
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: queueFile, options: .atomic) }
    }

    private func keepPosition() {
        keptPosition = position
        if let data = try? JSONEncoder().encode(KeptPosition(seconds: position)) { try? data.write(to: positionFile, options: .atomic) }
    }

    // MARK: What the screens ask for

    func play(_ tracks: [Track], from start: Int = 0) {
        guard !tracks.isEmpty else { return }
        var rng = SystemRandomNumberGenerator()
        queue.play(tracks, from: start, using: &rng)
        load(playing: true)
    }

    func shuffle(_ tracks: [Track]) {
        setShuffled(true)
        play(tracks, from: tracks.isEmpty ? 0 : Int.random(in: 0..<tracks.count))
    }

    func toggle() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil, !isPlaying else { return }
        if sounding == nil { load(at: position, playing: true) } else { start() }
    }

    func pause() {
        guard isPlaying else { return }
        position = now()
        node.pause()
        engine.pause()
        isPlaying = false
        stopTicking()
        publish()
    }

    func next() { if queue.advance(skipping: true) { load(playing: isPlaying) } }

    /// Back to the start of the song, or to the one before within its first three seconds.
    func previous() {
        if now() > 3 || !queue.goBack() { seek(to: 0) } else { load(playing: isPlaying) }
    }

    func jump(to id: UUID) { if queue.jump(to: id) { load(playing: true) } }

    func seek(to seconds: Double) {
        guard current != nil else { return }
        load(at: min(max(0, seconds), max(0, duration - 0.05)), playing: isPlaying)
    }

    func setShuffled(_ on: Bool) {
        var rng = SystemRandomNumberGenerator()
        edit { $0.setShuffled(on, using: &rng) }
    }

    func cycleRepeat() {
        edit { $0.repeatMode = switch $0.repeatMode { case .off: .all; case .all: .one; case .one: .off } }
    }

    func playNext(_ track: Track) { current == nil ? play([track]) : edit { $0.playNext(track) } }
    func addToQueue(_ track: Track) { current == nil ? play([track]) : edit { $0.append(track) } }
    func removeFromQueue(_ id: UUID) { edit { $0.remove(id) } }
    func moveUpNext(from: Int, to: Int) { edit { $0.moveUpNext(from: from, to: to) } }

    /// Takes a deleted song out of the queue; when it's the one playing, the next one plays.
    func forget(_ track: Track) {
        if current?.id == track.id {
            let playing = isPlaying, gone = queue.current?.id
            while current?.id == track.id, queue.advance(skipping: true), queue.current?.id != gone {}
            if current?.id == track.id { stop() } else { load(playing: playing) }
        }
        for e in queue.entries where e.track.id == track.id { removeFromQueue(e.id) }
    }

    // MARK: The engine

    private func stop() {
        discard()
        queue = PlayQueue()
        isPlaying = false
        position = 0
        duration = 0
        stopTicking()
        publish()
    }

    /// Changes the queue. When that changes what follows and the old one was already handed over, the song is loaded again where it is.
    private func edit(_ change: (inout PlayQueue) -> Void) {
        change(&queue)
        keepQueue()
        if let handedOver, handedOver.id != queue.following()?.id { load(at: now(), playing: isPlaying) }
    }

    private func discard() {
        generation += 1
        handedOver = nil
        sounding = nil
        node.stop()
    }

    /// Puts the queue's current song in the engine. One that can't be opened is passed over.
    private func load(at seconds: Double = 0, playing: Bool) {
        discard()
        var seconds = seconds
        for _ in queue.entries {
            guard let track = current else { break }
            if let file = try? AVAudioFile(forReading: library.fileURL(track)), file.length > 0 {
                let rate = file.processingFormat.sampleRate
                let start = min(AVAudioFramePosition(seconds * rate), file.length - 1)
                if node.outputFormat(forBus: 0) != file.processingFormat {
                    engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
                }
                sounding = Sounding(file: file, start: start, nodeStart: 0)
                duration = Double(file.length) / rate
                position = Double(start) / rate
                schedule(file, from: start)
                isPlaying = false
                if playing { self.start() } else { stopTicking(); publish() }
                return
            }
            library.message = "Couldn't play \(track.title)"
            let isThere = FileManager.default.fileExists(atPath: library.fileURL(track).path(percentEncoded: false))
            Self.note("song \(track.id) (\(track.format)) passed over: its file \(isThere ? "can't be read" : "is missing")")
            seconds = 0
            guard queue.advance(skipping: true) else { break }
        }
        isPlaying = false
        stopTicking()
        publish()
    }

    private func start() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            if !engine.isRunning { try engine.start() }
            node.play()
            isPlaying = true
            startTicking()
        } catch {
            isPlaying = false
            stopTicking()
            library.message = "Playback couldn't start. \(error.localizedDescription)"
            Self.note("couldn't start: \(Journal.words(error))")
        }
        publish()
    }

    private func schedule(_ file: AVAudioFile, from start: AVAudioFramePosition) {
        let generation = generation
        node.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(file.length - start), at: nil,
                             completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { @MainActor in self?.ended(generation) }
        }
    }

    private func ended(_ generation: Int) {
        guard generation == self.generation, let done = sounding else { return }
        if let track = current { library.countPlay(track.id) }
        if let next = handedOver, next.id == queue.following()?.id, queue.advance() {
            handedOver = nil
            sounding = Sounding(file: next.file, start: 0, nodeStart: done.nodeStart + done.file.length - done.start)
            duration = Double(next.file.length) / next.file.processingFormat.sampleRate
            position = now()
            publish()
        } else if queue.advance() {
            load(playing: isPlaying)
        } else {
            load(playing: false) // the end: back to the start of the last song, paused
        }
    }

    /// Hands the next song to the engine once this one is nearly over. Another format needs the engine set up again, at the change.
    private func handOver() {
        guard handedOver == nil, let sounding, duration - position < 5, let next = queue.following(),
              let file = try? AVAudioFile(forReading: library.fileURL(next.track)), file.length > 0,
              file.processingFormat == sounding.file.processingFormat else { return }
        handedOver = (next.id, file)
        schedule(file, from: 0)
    }

    private func now() -> Double {
        guard isPlaying, let sounding, let time = node.lastRenderTime, time.isSampleTimeValid,
              let played = node.playerTime(forNodeTime: time) else { return position }
        let frame = sounding.start + played.sampleTime - sounding.nodeStart
        return min(max(0, Double(frame) / sounding.file.processingFormat.sampleRate), duration)
    }

    private func startTicking() {
        ticker?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.position = self.now()
                self.handOver()
                if abs(self.position - self.keptPosition) >= 5 { self.keepPosition() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    private static func note(_ what: String) { Journal.shared.note("player", what) }

    // MARK: Calls, headphones, the lock screen

    private func listen() {
        func on(_ name: Notification.Name, _ object: Any?, _ work: @escaping @MainActor (Player, Notification) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { if let self { work(self, note) } }
            })
        }
        on(AVAudioSession.interruptionNotification, nil) { player, note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            if type == .began {
                Self.note("interrupted\(player.isPlaying ? " while playing" : "")")
                player.resumeAfterInterruption = player.isPlaying
                player.pause()
            } else if type == .ended {
                let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                if player.resumeAfterInterruption, options.contains(.shouldResume) { player.resume() }
                player.resumeAfterInterruption = false
            }
        }
        on(AVAudioSession.routeChangeNotification, nil) { player, note in
            // Headphones pulled out: pause, never play on out loud.
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            if reason == .oldDeviceUnavailable { player.pause() }
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ", ")
            Self.note("sound goes to \(outputs.isEmpty ? "nothing" : outputs) (reason \(reason?.rawValue ?? 0))")
        }
        on(.AVAudioEngineConfigurationChange, engine) { player, _ in
            // The output changed and the engine stopped itself: carry on from the same place.
            if !player.engine.isRunning, player.isPlaying { player.load(at: player.position, playing: true) }
        }
        on(AVAudioSession.mediaServicesWereResetNotification, nil) { player, _ in
            Self.note("iOS started its audio again")
            if player.current != nil { player.load(at: player.position, playing: player.isPlaying) }
        }
    }

    private func takeRemoteCommands() {
        let remote = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ work: @escaping @MainActor (Player, MPRemoteCommandEvent) -> Void) {
            command.addTarget { @Sendable [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, self.current != nil else { return .noActionableNowPlayingItem }
                    work(self, event)
                    return .success
                }
            }
        }
        on(remote.playCommand) { p, _ in p.resume() }
        on(remote.pauseCommand) { p, _ in p.pause() }
        on(remote.togglePlayPauseCommand) { p, _ in p.toggle() }
        on(remote.nextTrackCommand) { p, _ in p.next() }
        on(remote.previousTrackCommand) { p, _ in p.previous() }
        on(remote.changePlaybackPositionCommand) { p, event in
            if let to = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime { p.seek(to: to) }
        }
    }

    /// Tells the lock screen and Control Center what's playing. They run the clock themselves between calls.
    private func publish() {
        keepQueue()
        keepPosition()
        let center = MPNowPlayingInfoCenter.default()
        guard let track = current else { center.nowPlayingInfo = nil; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let name = track.artName, let image = Covers.shared.load(name, side: 600) { info[MPMediaItemPropertyArtwork] = Self.artwork(image) }
        center.nowPlayingInfo = info
    }

    /// The system asks for the picture off the main thread, so this closure can't belong to the player.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
