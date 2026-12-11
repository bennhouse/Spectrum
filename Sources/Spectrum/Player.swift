import AVFoundation
import Synchronization

/// Position and state shared with the audio thread.
final class PlayState: Sendable {
    let position = Atomic<Int>(0)
    let running = Atomic<Bool>(false)
}

/// Plays the file from any point. When its samples are already decoded in memory they are read
/// straight from there (any format Spectrum opens); otherwise AVAudioPlayer plays the file itself
/// (the formats macOS reads).
@MainActor
final class Player {
    private var engine: AVAudioEngine?
    private var state = PlayState()
    private var rate = 0.0
    private var source: PCM?
    private var fallback: AVAudioPlayer?
    private var fallbackURL: URL?

    /// Seconds from the start of the file, or nil when nothing was played yet.
    var time: Double? {
        if let fallback { return fallback.currentTime }
        guard engine != nil, rate > 0 else { return nil }
        return Double(state.position.load(ordering: .relaxed)) / rate
    }

    var isPlaying: Bool {
        if let fallback { return fallback.isPlaying }
        return engine != nil && state.running.load(ordering: .relaxed)
    }

    /// Starts at `seconds`. `pcm` is used when it holds the whole stream. False if it can't play.
    @discardableResult
    func play(url: URL, pcm: PCM?, sampleRate: Int, at seconds: Double) -> Bool {
        if let pcm, pcm.base == 0, pcm.frames == pcm.total, sampleRate > 0, !pcm.kept.isEmpty {
            stopFallback()
            if source !== pcm || engine == nil { build(pcm, sampleRate: sampleRate) }
            guard let engine else { return false }
            state.position.store(max(0, min(pcm.frames, Int(seconds * rate))), ordering: .relaxed)
            state.running.store(true, ordering: .relaxed)
            if !engine.isRunning { try? engine.start() }
            return engine.isRunning
        }
        teardown()
        if fallback == nil || fallbackURL != url {
            fallback = try? AVAudioPlayer(contentsOf: url)
            fallbackURL = url
            fallback?.prepareToPlay()
        }
        guard let fallback else { return false }
        fallback.currentTime = max(0, min(fallback.duration, seconds))
        return fallback.play()
    }

    func pause() {
        fallback?.pause()
        state.running.store(false, ordering: .relaxed)
        engine?.pause()
    }

    /// Forgets the file (a new one was opened).
    func stop() {
        teardown()
        stopFallback()
    }

    private func stopFallback() {
        fallback?.stop()
        fallback = nil
        fallbackURL = nil
    }

    private func teardown() {
        state.running.store(false, ordering: .relaxed)
        engine?.stop()
        engine = nil
        source = nil
    }

    private func build(_ pcm: PCM, sampleRate: Int) {
        teardown()
        rate = Double(sampleRate)
        state = PlayState()
        let state = self.state
        // Stereo out: the first two channels kept (a mono file on both sides).
        let left = pcm.planes[0]
        let right = pcm.planes.count > 1 ? pcm.planes[1] : pcm.planes[0]
        let total = pcm.frames
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
        let node = AVAudioSourceNode(format: format) { _, _, count, list -> OSStatus in
            let n = Int(count)
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            let running = state.running.load(ordering: .relaxed)
            let p = state.position.load(ordering: .relaxed)
            let avail = running ? max(0, min(n, total - p)) : 0
            for (i, buf) in buffers.enumerated() {
                guard let out = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let src = i == 0 ? left : right
                if avail > 0 { out.update(from: src + p, count: avail) }
                if avail < n { (out + avail).initialize(repeating: 0, count: n - avail) }
            }
            if running {
                state.position.store(p + avail, ordering: .relaxed)
                if p + avail >= total { state.running.store(false, ordering: .relaxed) }
            }
            return noErr
        }
        let engine = AVAudioEngine()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        self.engine = engine
        source = pcm
    }
}
