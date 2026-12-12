import AppKit
import Combine

/// State of the window, as Spek's SpekSpectrogram keeps it: the file, stream, channel, window
/// function and size, dynamic range and palette; the keys change them (see `key`).
@MainActor
final class Model: ObservableObject {
    static let shared = Model()

    static let minRange = -140, maxRange = 0
    static let minBits = 8, maxBits = 14
    /// Above this many frames (about 24 minutes at 44.1 kHz) a file is analysed a stretch at a time.
    // SPECTRUM_LONG / SPECTRUM_STRETCH (frames) lower them for tests.
    nonisolated static let longFrames = ProcessInfo.processInfo.environment["SPECTRUM_LONG"].flatMap { Int($0) } ?? 64_000_000
    nonisolated static let stretchFrames = ProcessInfo.processInfo.environment["SPECTRUM_STRETCH"].flatMap { Int($0) } ?? 16_000_000

    @Published private(set) var path: String?
    @Published private(set) var desc = ""
    @Published private(set) var duration = 0.0
    @Published private(set) var sampleRate = 0
    @Published private(set) var image: CGImage?
    @Published private(set) var busy = false

    @Published var palette: Palette { didSet { save(); repaint() } }
    @Published var window: WindowFunction { didSet { save(); restart() } }
    @Published var bits: Int { didSet { save(); restart() } }
    @Published var lower: Int { didSet { save(); repaint() } }
    @Published var upper: Int { didSet { save(); repaint() } }
    /// Logarithmic frequency axis instead of Spek's linear one.
    @Published var logScale: Bool { didSet { save(); repaint() } }

    /// Zoom: the seconds and the frequencies (Hz) on screen; nil = all of them.
    @Published private(set) var timeRange: ClosedRange<Double>?
    @Published private(set) var freqRange: ClosedRange<Double>?
    private var zoomStack: [(ClosedRange<Double>?, ClosedRange<Double>?)] = []

    /// Is it really lossless: computed from the whole file once its analysis ends.
    @Published private(set) var verdict: Verdict?
    /// Peak level and clipped stretches of the stream.
    @Published private(set) var levels: Levels?

    /// Where playback is (seconds), and whether it runs.
    /// Not published: it changes 30 times a second and goes straight to the view.
    private(set) var playhead: Double? {
        didSet {
            MainView.current?.playhead = playhead
            if hasCursor != (playhead != nil) { hasCursor = playhead != nil }
        }
    }
    @Published private(set) var isPlaying = false
    /// A cursor is on the spectrogram (placed with a click, or left by playback).
    @Published private(set) var hasCursor = false
    private let player = Player()
    private var playTimer: Timer?

    private(set) var streams = 0
    private(set) var channels = 0
    private var stream = 0
    private var channel = 0
    /// Columns of the spectrogram = its width in pixels; set by the view.
    private var columns = 0

    private var job: Job?
    /// The spectrogram on screen (the hover readout reads its values).
    private(set) var spectrogram: Spectrogram?
    private var verdictKey: (path: String, stream: Int, channel: Int)?
    private var cachedLevels: (path: String, stream: Int, levels: Levels)?
    // The last file's probe and decoded samples, reused while only the view changes.
    private var cachedInfo: (path: String, stream: Int, info: AudioInfo)?
    private var cachedPCM: (path: String, stream: Int, pcm: PCM)?

    /// Timing of the last analysis, for the command-line test mode.
    var onFinished: ((Double) -> Void)?

    private init() {
        let d = UserDefaults.standard
        palette = Palette(rawValue: d.object(forKey: "palette") as? Int ?? Palette.default.rawValue) ?? .sox
        window = WindowFunction(rawValue: d.integer(forKey: "window")) ?? .hann
        let b = d.integer(forKey: "bits")
        bits = (Self.minBits...Self.maxBits).contains(b) ? b : 11
        let l = d.object(forKey: "lower") as? Int ?? -120
        let u = d.object(forKey: "upper") as? Int ?? 0
        let lo = max(Self.minRange, min(l, Self.maxRange - 1))
        lower = lo
        upper = max(lo + 1, min(u, Self.maxRange))
        logScale = d.bool(forKey: "logScale")
    }

    /// The command-line renderer changes settings for one picture only.
    var persists = true

    private func save() {
        guard persists else { return }
        let d = UserDefaults.standard
        d.set(palette.rawValue, forKey: "palette")
        d.set(window.rawValue, forKey: "window")
        d.set(bits, forKey: "bits")
        d.set(lower, forKey: "lower")
        d.set(upper, forKey: "upper")
        d.set(logScale, forKey: "logScale")
    }

    var nyquist: Double { Double(sampleRate) / 2 }
    /// The seconds on screen.
    var shownTime: ClosedRange<Double> { timeRange ?? 0...max(duration, 0.001) }
    /// The frequency axis on screen.
    var frequencyView: FrequencyView {
        FrequencyView(low: freqRange?.lowerBound ?? 0, high: freqRange?.upperBound ?? max(nyquist, 1), log: logScale)
    }
    var isZoomed: Bool { timeRange != nil || freqRange != nil }

    // MARK: Zoom

    /// Zooms to the given stretch (nil keeps that axis as it is); Zoom Out goes back step by step.
    func zoom(time: ClosedRange<Double>?, freq: ClosedRange<Double>?) {
        guard duration > 0, sampleRate > 0 else { return }
        var t = timeRange, f = freqRange
        if let time {
            let lo = max(0, time.lowerBound), hi = min(duration, time.upperBound)
            if hi - lo >= 0.05 { t = lo...hi }
        }
        if let freq {
            let lo = max(0, freq.lowerBound), hi = min(nyquist, freq.upperBound)
            if hi - lo >= 100 { f = lo...hi }
        }
        guard t != timeRange || f != freqRange else { return }
        zoomStack.append((timeRange, freqRange))
        apply(t, f)
    }

    func zoomOut() {
        guard let (t, f) = zoomStack.popLast() else { resetZoom(); return }
        apply(t, f)
    }

    func resetZoom() {
        zoomStack.removeAll()
        apply(nil, nil)
    }

    private func apply(_ t: ClosedRange<Double>?, _ f: ClosedRange<Double>?) {
        let timeChanged = t != timeRange
        timeRange = t
        freqRange = f
        if timeChanged { restart() } else { repaint() }
    }

    // MARK: Playback

    /// Plays from `seconds`, or from the cursor, or from the start when there is no cursor
    /// (or it was left at the end).
    func play(at seconds: Double? = nil) {
        guard let path, duration > 0 else { return }
        let from = min(max(0, seconds ?? playhead.flatMap { $0 < duration - 0.05 ? $0 : nil } ?? 0), duration)
        let pcm = cachedPCM.flatMap { $0.path == path && $0.stream == stream ? $0.pcm : nil }
        guard player.play(url: URL(fileURLWithPath: path), pcm: pcm, sampleRate: sampleRate, at: from) else {
            NSSound.beep(); return
        }
        playhead = from
        isPlaying = true
        playTimer?.invalidate()
        playTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func pause() {
        player.pause()
        tick()
    }

    func playPause() { isPlaying ? pause() : play() }

    /// A click on the spectrogram: the cursor goes there (playback, if running, jumps there too).
    func placeCursor(_ seconds: Double) {
        guard path != nil, duration > 0 else { return }
        if isPlaying { play(at: seconds) } else { playhead = min(max(0, seconds), duration) }
    }

    /// Esc: stops playback and removes the cursor; with no cursor, zooms out a step.
    func escape() {
        if isPlaying || playhead != nil { stopPlayback() } else if isZoomed { zoomOut() }
    }

    private func tick() {
        playhead = player.time ?? playhead
        if isPlaying != player.isPlaying { isPlaying = player.isPlaying }
        if !isPlaying { playTimer?.invalidate(); playTimer = nil }
    }

    private func stopPlayback() {
        player.stop()
        playTimer?.invalidate(); playTimer = nil
        isPlaying = false
        playhead = nil
    }

    var fileName: String? { path.map { ($0 as NSString).lastPathComponent } }

    func open(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        stopPlayback()
        path = url.path
        stream = 0
        channel = 0
        zoomStack.removeAll()
        timeRange = nil
        freqRange = nil
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        restart()
    }

    func setColumns(_ n: Int) {
        guard n != columns else { return }
        columns = n
        restart()
    }

    func resetDefaults() {
        palette = .default; window = .hann; bits = 11; lower = -120; upper = 0; logScale = false
    }

    /// Spek's keys: c/C channel, f/F window function, l/L lower limit, p/P palette,
    /// s/S stream, u/U upper limit, w/W window size. Lowercase goes forward, uppercase back.
    func key(_ k: Character) {
        switch k {
        case "c": if channels > 0 { channel = (channel + 1) % channels; restart() }
        case "C": if channels > 0 { channel = (channel - 1 + channels) % channels; restart() }
        case "f": window = WindowFunction(rawValue: (window.rawValue + 1) % 3)!
        case "F": window = WindowFunction(rawValue: (window.rawValue + 2) % 3)!
        case "l": lower = min(lower + 1, upper - 1)
        case "L": lower = max(lower - 1, Self.minRange)
        case "p": palette = Palette(rawValue: (palette.rawValue + 1) % 3)!
        case "P": palette = Palette(rawValue: (palette.rawValue + 2) % 3)!
        case "s": if streams > 0 { stopPlayback(); stream = (stream + 1) % streams; channel = 0; restart() }
        case "S": if streams > 0 { stopPlayback(); stream = (stream - 1 + streams) % streams; channel = 0; restart() }
        case "u": upper = min(upper + 1, Self.maxRange)
        case "U": upper = max(upper - 1, lower + 1)
        case "w": bits = min(bits + 1, Self.maxBits)
        case "W": bits = max(bits - 1, Self.minBits)
        default: break
        }
    }

    // MARK: Analysis

    private func repaint() {
        guard let s = spectrogram else { return }
        let p = palette, l = lower, u = upper, fv = frequencyView, nyq = nyquist
        DispatchQueue.global(qos: .userInteractive).async {
            let img = Painter.image(s, palette: p, lower: l, upper: u, freq: fv, nyquist: nyq)
            DispatchQueue.main.async { if self.spectrogram === s { self.image = img } }
        }
    }

    private func restart() {
        job?.cancel()
        job = nil
        guard let path, columns > 0 else { return }
        let job = Job()
        self.job = job
        busy = true
        let stream = self.stream, channel = self.channel, bits = self.bits, window = self.window
        let columns = self.columns
        let info0 = cachedInfo.flatMap { $0.path == path && $0.stream == stream ? $0.info : nil }
        let pcm0 = cachedPCM.flatMap { $0.path == path && $0.stream == stream && $0.pcm.plane(channel: channel) != nil ? $0.pcm : nil }
        // Keep the old picture until the first new columns arrive, unless it's another file.
        if info0 == nil { image = nil; spectrogram = nil }
        if let k = verdictKey, k.path != path || k.stream != stream || k.channel != channel { verdict = nil; verdictKey = nil }
        let levels0 = cachedLevels.flatMap { $0.path == path && $0.stream == stream ? $0.levels : nil }
        levels = levels0
        let range = timeRange
        let started = Date()

        DispatchQueue.global(qos: .userInitiated).async {
            let info = info0 ?? Probe.run(path, stream: stream)
            trace("probe", started)
            if job.isCancelled { return }
            DispatchQueue.main.async {
                guard self.job === job else { return }
                self.cachedInfo = (path, stream, info)
                self.streams = info.streams
                self.channels = info.channels
                self.duration = info.error == nil ? info.duration : 0
                self.sampleRate = info.error == nil ? info.sampleRate : 0
                self.desc = Self.describe(info, stream: stream, channel: channel, nfft: 1 << bits, window: window)
                if info.error != nil { self.image = nil; self.spectrogram = nil; self.busy = false }
            }
            guard info.error == nil else { return }
            let frames = Int(info.duration * Double(info.sampleRate))
            guard frames > 0 else { return }

            let from = range.map { max(0, min(frames - 1, Int($0.lowerBound * Double(info.sampleRate)))) } ?? 0
            let to = range.map { max(from + 1, min(frames, Int($0.upperBound * Double(info.sampleRate)))) } ?? frames
            let spec = Spectrogram(columns: columns, bits: bits, window: window, from: from, to: to)
            var scanned: Levels? = levels0 == nil ? Levels() : nil
            var slices = frames > info.sampleRate * 20 ? min(8, Tools.performanceCores) : 1
            // Slices decoded at once: one per performance core for anything longer than 20 s.
            // WMA doesn't seek to the exact sample: decoded in one piece, so columns line up as in Spek.
            if info.codec.hasPrefix("Windows Media") { slices = 1 }
            // SPECTRUM_SLICES=n: forces the number of slices (tests compare 1 with the default).
            if let s = ProcessInfo.processInfo.environment["SPECTRUM_SLICES"].flatMap({ Int($0) }), s > 0 { slices = s }

            /// Decodes `pcm` (unless it is already complete) and computes every column it covers.
            /// While the decoders run, columns are computed and shown every 150 ms on two cores (more
            /// would slow the decoders down); everything left is done at once at the end.
            func process(_ pcm: PCM, decode: Bool) -> Bool {
                let signal = DispatchSemaphore(value: 0)
                let finished = Flag()
                if decode {
                    let decoder = Decoder()
                    job.decoder = decoder
                    Thread.detachNewThread {
                        decoder.decode(path: path, stream: stream, info: info, into: pcm) { signal.signal() }
                        if !decoder.cancelled { pcm.markComplete() }
                        trace("decoded", started)
                        finished.set()
                        signal.signal()
                    }
                } else {
                    finished.set()
                }
                var lastPass = Date.distantPast
                while !job.isCancelled {
                    let end = finished.value
                    if !end {
                        _ = signal.wait(timeout: .now() + .milliseconds(150))
                        if Date().timeIntervalSince(lastPass) < 0.15 { continue }
                    }
                    if job.isCancelled { return false }
                    lastPass = Date()
                    let changed = spec.compute(pcm: pcm, channel: channel, workers: end ? 0 : 2) { job.isCancelled }
                    if changed {
                        let (p, l, u, fv) = DispatchQueue.main.sync { (self.palette, self.lower, self.upper, self.frequencyView) }
                        let img = Painter.image(spec, palette: p, lower: l, upper: u, freq: fv, nyquist: Double(info.sampleRate) / 2)
                        DispatchQueue.main.async {
                            guard self.job === job else { return }
                            self.spectrogram = spec
                            self.image = img
                        }
                    }
                    if end && (!changed || spec.finishedCount == columns) { break }
                }
                return !job.isCancelled
            }

            var cachePCM: PCM?
            if let pcm0 {
                guard process(pcm0, decode: false) else { return }
                scanned?.scan(pcm0.planes, frames: pcm0.frames)
            } else if frames <= Self.longFrames {
                // Keep every channel when it fits in about 384 MB, otherwise just this one.
                let all = frames * info.channels <= 96_000_000
                let pcm = PCM(frames: frames, channels: info.channels, kept: all ? Array(0..<info.channels) : [channel], slices: slices)
                guard process(pcm, decode: true) else { return }
                if pcm.complete {
                    cachePCM = pcm
                    scanned?.scan(pcm.planes, frames: pcm.frames)
                } else {
                    scanned = nil
                }
            } else {
                // Very long files (Spek streams them): decoded a stretch of columns at a time, about
                // 16 M samples each (6 minutes at 44.1 kHz), so memory stays small. Not kept.
                // Levels only when the whole file goes through (not zoomed), from this channel.
                if range != nil { scanned = nil }
                scanned?.onlyChannel = info.channels > 1 ? channel : nil
                var c0 = 0, scannedTo = 0
                while c0 < columns {
                    let lo = max(0, spec.interval(c0).2[0] - spec.nfft)
                    var c1 = c0 + 1
                    while c1 < columns, spec.interval(c1).1 - lo <= Self.stretchFrames { c1 += 1 }
                    let hi = min(frames, spec.interval(c1 - 1).1)
                    let pcm = PCM(frames: hi - lo, channels: info.channels, kept: [channel], slices: slices, base: lo, total: frames)
                    guard process(pcm, decode: true) else { return }
                    // Stretches overlap by one FFT: each sample is scanned once.
                    if hi > scannedTo {
                        let skip = max(0, scannedTo - lo)
                        scanned?.scan(pcm.planes.map { $0 + skip }, frames: hi - lo - skip, offset: lo + skip)
                        scannedTo = hi
                    }
                    c0 = c1
                }
            }
            if job.isCancelled { return }
            trace("computed", started)
            // The verdict needs the whole file: only from an analysis that isn't zoomed in time.
            let verdict = range == nil && spec.finishedCount == columns
                ? Verdict.judge(Profile.from(spec, nyquist: Double(info.sampleRate) / 2), codecName: info.codecName) : nil
            let elapsed = Date().timeIntervalSince(started)
            DispatchQueue.main.async {
                guard self.job === job else { return }
                if let cachePCM { self.cachedPCM = (path, stream, cachePCM) }
                if let verdict { self.verdict = verdict; self.verdictKey = (path, stream, channel) }
                if let scanned { self.levels = scanned; self.cachedLevels = (path, stream, scanned) }
                self.busy = false
                self.onFinished?(elapsed)
            }
        }
    }

    /// The line under the file name, as spek_pipeline_desc builds it.
    static func describe(_ info: AudioInfo, stream: Int, channel: Int, nfft: Int, window: WindowFunction) -> String {
        var items: [String] = []
        if !info.codec.isEmpty { items.append(info.codec) }
        if info.bitRate > 0 { items.append("\((info.bitRate + 500) / 1000) kbps") }
        if info.sampleRate > 0 { items.append("\(info.sampleRate) Hz") }
        if info.bitsPerSample > 0 && info.bitRate == 0 {
            items.append("\(info.bitsPerSample) \(info.bitsPerSample == 1 ? "bit" : "bits")")
        }
        if info.channels > 0 { items.append("channel \(channel + 1) / \(info.channels)") }
        if info.error == nil {
            items.append("W:\(nfft)")
            items.append("F:\(window.name)")
        }
        let desc = items.joined(separator: ", ")
        let error = info.error ?? ""
        if desc.isEmpty { return error }
        if stream < info.streams && info.error == nil { return "Stream \(stream + 1) / \(info.streams): \(desc)" }
        if !error.isEmpty { return "\(error): \(desc)" }
        return desc
    }
}

final class Job: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var decoder: Decoder?
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; let d = decoder; lock.unlock(); d?.cancel() }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func set() { lock.lock(); flag = true; lock.unlock() }
}

private let tracing = ProcessInfo.processInfo.environment["SPECTRUM_TRACE"] != nil
/// SPECTRUM_TRACE=1: prints when each step of an analysis ends.
func trace(_ what: String, _ start: Date) {
    if tracing { print(String(format: "  %@ %.3f s", what, Date().timeIntervalSince(start))) }
}
