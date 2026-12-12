import Accelerate
import Foundation

// What Spectrum reads from a file beyond the picture: the average spectrum and its cut-off (is it
// really lossless?), the peak level and the clipped stretches. Shared by the main window and the
// batch window.

/// The whole file's average spectrum: one value in dB per band, from 0 Hz to Nyquist.
struct Profile {
    let levels: [Float]
    let nyquist: Double

    /// From a finished spectrogram: the mean of every column, band by band.
    static func from(_ s: Spectrogram, nyquist: Double) -> Profile {
        var out = [Float](repeating: 0, count: s.bands)
        let n = Float(s.columns)
        for c in 0..<s.columns {
            let col = s.values + c * s.bands
            for b in 0..<s.bands { out[b] += max(col[b], -160) / n }
        }
        return Profile(levels: out, nyquist: nyquist)
    }

    /// From samples: `count` Hann-windowed FFTs of `nfft` spread evenly over the plane.
    static func from(plane: UnsafeMutablePointer<Float>, frames: Int, nyquist: Double, nfft: Int = 4096, count: Int = 400) -> Profile? {
        guard frames >= nfft else { return nil }
        let bits = Int(log2(Double(nfft)))
        guard let setup = vDSP_create_fftsetup(vDSP_Length(bits), FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }
        var win = [Float](repeating: 0, count: nfft)
        vDSP_hann_window(&win, vDSP_Length(nfft), Int32(vDSP_HANN_DENORM))
        let bands = nfft / 2 + 1
        var acc = [Float](repeating: 0, count: bands)
        var input = [Float](repeating: 0, count: nfft)
        var re = [Float](repeating: 0, count: nfft / 2), im = [Float](repeating: 0, count: nfft / 2)
        let n2 = Float(nfft) * Float(nfft)
        let steps = max(1, min(count, frames / nfft))
        for k in 0..<steps {
            let start = Int(Int64(k) * Int64(frames - nfft) / Int64(max(1, steps - 1)))
            vDSP_vmul(plane + start, 1, win, 1, &input, 1, vDSP_Length(nfft))
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    input.withUnsafeBufferPointer {
                        $0.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: nfft / 2) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(nfft / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, vDSP_Length(bits), FFTDirection(FFT_FORWARD))
                }
            }
            for i in 0..<bands {
                let r: Float, m: Float
                if i == 0 { r = re[0] / 2; m = 0 } else if i == nfft / 2 { r = im[0] / 2; m = 0 } else { r = re[i] / 2; m = im[i] / 2 }
                acc[i] += max(10 * log10f((r * r + m * m) / n2), -160) / Float(steps)
            }
        }
        return Profile(levels: acc, nyquist: nyquist)
    }

    func band(_ f: Double) -> Int { max(0, min(levels.count - 1, Int((f / nyquist * Double(levels.count - 1)).rounded()))) }
    func frequency(_ band: Int) -> Double { Double(band) / Double(levels.count - 1) * nyquist }

    /// Mean level between two frequencies.
    func mean(_ f0: Double, _ f1: Double) -> Float {
        let a = band(f0), b = max(a, band(f1))
        return levels[a...b].reduce(0, +) / Float(b - a + 1)
    }
}

/// Whether the file holds the full band its format allows, or was cut by a lossy encoder.
struct Verdict: Equatable {
    enum Kind { case fullBand, lossySource, cutOff, rollOff, upsampled, limited }
    let kind: Kind
    /// Where the spectrum ends (Hz), when it ends before Nyquist.
    let cutoff: Double?
    let nyquist: Double
    /// The file's codec is lossless (FLAC, ALAC, WAV…).
    var lossless = true

    var tone: StatusTone {
        switch kind {
        case .fullBand: .positive
        case .lossySource: .danger
        case .cutOff: (cutoff ?? 0) < 19_000 ? .caution : .positive
        case .rollOff, .upsampled, .limited: .caution
        }
    }

    /// Short text for the badge and the batch table.
    var short: String {
        switch kind {
        case .fullBand: "Full band"
        case .lossySource: "Lossy source, \(Self.khz(cutoff ?? 0))"
        case .cutOff: "Cut-off \(Self.khz(cutoff ?? 0))"
        case .rollOff: "Roll-off \(Self.khz(cutoff ?? 0))"
        case .upsampled: "Upsampled, \(Self.khz(cutoff ?? 0))"
        case .limited: "Up to \(Self.khz(nyquist))"
        }
    }

    /// One sentence for the tooltip.
    var detail: String {
        switch kind {
        case .fullBand:
            lossless
                ? "The spectrum reaches \(Self.khz(nyquist)) with no sharp cut: nothing suggests a lossy source."
                : "The spectrum reaches \(Self.khz(nyquist)) with no sharp cut: a high-bitrate encode that kept the full band."
        case .lossySource:
            "A lossless file whose spectrum stops sharply at \(Self.khz(cutoff ?? 0)), \(Self.typical(cutoff ?? 0)): it was most likely made from a lossy file."
        case .cutOff:
            "The encoder's low-pass stops the spectrum at \(Self.khz(cutoff ?? 0)), \(Self.typical(cutoff ?? 0))."
        case .rollOff:
            "The spectrum fades gradually from about \(Self.khz(cutoff ?? 0)) with no sharp edge: an old or filtered recording more than an encoder. Can't tell for sure."
        case .upsampled:
            "The spectrum stops sharply at \(Self.khz(cutoff ?? 0)), far below the \(Self.khz(nyquist)) this sample rate allows: most likely converted up from 44.1 or 48 kHz. The edge is the resampler's, not a lossy encoder's."
        case .limited:
            "The sample rate limits the spectrum to \(Self.khz(nyquist)): too low to tell a lossy source."
        }
    }

    static func khz(_ f: Double) -> String { String(format: "%.1f kHz", f / 1000) }

    /// Usual MP3/AAC low-pass at each bitrate (LAME's defaults).
    static func typical(_ f: Double) -> String {
        switch f {
        case ..<12_000: "typical of 64 kbps or less"
        case ..<15_000: "typical of 96-112 kbps"
        case ..<17_000: "typical of 128 kbps"
        case ..<18_700: "typical of 160-192 kbps"
        case ..<19_800: "typical of 192-256 kbps or VBR V0"
        default: "typical of 256-320 kbps"
        }
    }

    /// Codecs that store the signal exactly (ffprobe short names).
    static func isLossless(_ codecName: String) -> Bool {
        codecName.hasPrefix("pcm_") || ["flac", "alac", "ape", "wavpack", "tta", "mlp", "truehd", "wmalossless", "shorten", "tak"].contains(codecName)
    }

    /// Finds where the spectrum ends and how sharply: an encoder's low-pass drops tens of dB in a
    /// few hundred Hz, a recording's natural roll-off fades over kilohertz.
    /// nil when there is too little signal to judge (silence, a few milliseconds).
    static func judge(_ p: Profile, codecName: String) -> Verdict? {
        guard var v = judgeKind(p, codecName: codecName) else { return nil }
        v.lossless = isLossless(codecName)
        return v
    }

    private static func judgeKind(_ p: Profile, codecName: String) -> Verdict? {
        let nyq = p.nyquist
        guard nyq >= 15_000 else { return Verdict(kind: .limited, cutoff: nil, nyquist: nyq) }
        // Smoothed over about 300 Hz, so single tones don't count as an edge.
        let k = max(1, p.band(300))
        let lv = p.levels
        var s = [Float](repeating: 0, count: lv.count)
        for i in lv.indices {
            let a = max(0, i - k / 2), b = min(lv.count - 1, i + k / 2)
            s[i] = lv[a...b].reduce(0, +) / Float(b - a + 1)
        }
        func at(_ f: Double) -> Float { s[p.band(f)] }
        let ref = Profile(levels: s, nyquist: nyq).mean(2_000, 8_000)
        let top = Profile(levels: s, nyquist: nyq).mean(nyq * 0.95, nyq * 0.985)
        // Little difference between the music and the top of the band: full band.
        if ref < -95 { return nil }
        if ref - top < 25 { return Verdict(kind: .fullBand, cutoff: nil, nyquist: nyq) }
        // The edge: where the content really ends, the highest frequency still clearly above the
        // floor at the top of the band. (Not halfway between music and floor: music that is very
        // quiet up high would put the edge kilohertz below the real cliff.)
        // Below about -125 dB is an encoder's or resampler's leftover, not music.
        let floor = max(top + 12, -125)
        var edge = p.band(5_000)
        for i in stride(from: p.band(nyq * 0.985), through: p.band(5_000), by: -1) where s[i] > floor { edge = i; break }
        let fc = p.frequency(edge)
        if fc >= nyq * 0.97 { return Verdict(kind: .fullBand, cutoff: nil, nyquist: nyq) }
        // Sharp: a drop of 20 dB or more within about 1 kHz, or digital silence above the edge
        // (an encoder's low-pass leaves almost nothing, around -135 dB; noise and old recordings don't).
        let drop = at(max(0, fc - 500)) - at(min(nyq, fc + 500))
        if drop >= 20 || top < -115 {
            // High sample rate cut near 20-24 kHz: a 44.1/48 kHz source converted up.
            if nyq > 24_500, fc >= 19_500 { return Verdict(kind: .upsampled, cutoff: fc, nyquist: nyq) }
            return Verdict(kind: isLossless(codecName) ? .lossySource : .cutOff, cutoff: fc, nyquist: nyq)
        }
        // No sharp edge and signal near the top: the band is full, only quieter up high.
        if fc >= nyq * 0.9 || top > -120 { return Verdict(kind: .fullBand, cutoff: nil, nyquist: nyq) }
        return Verdict(kind: .rollOff, cutoff: fc, nyquist: nyq)
    }
}

/// Peak level and clipping, over every decoded channel.
struct Levels: Equatable {
    /// Highest absolute sample (1 = 0 dBFS; decoded lossy files can go above).
    var peak: Float = 0
    /// Clipped stretches: at least 3 samples in a row at full scale. Their start, in frames.
    var clips: [Int] = []
    /// Stretches found in total (`clips` keeps the first 5000).
    var clipCount = 0
    /// Set when only one channel was scanned (very long files): its number, from 0.
    var onlyChannel: Int?

    var peakDB: Double { peak > 0 ? 20 * log10(Double(peak)) : -.infinity }

    var short: String {
        let p = peakDB.isFinite ? String(format: "Peak %+.1f dBFS", peakDB).replacingOccurrences(of: "+0.0", with: "0.0").replacingOccurrences(of: "-0.0", with: "0.0") : "Silent"
        return clipCount > 0 ? "\(p), \(clipCount) \(clipCount == 1 ? "clip" : "clips")" : p
    }

    var tone: StatusTone { clipCount > 0 || peak > 1 ? .danger : (peakDB > -0.3 ? .caution : .positive) }

    var detail: String {
        var s = peakDB.isFinite ? String(format: "Highest sample %.2f dBFS.", peakDB) : "No signal."
        if peak > 1 { s += " Above full scale: it would clip once converted to integer samples." }
        s += clipCount > 0
            ? " \(clipCount) clipped \(clipCount == 1 ? "stretch" : "stretches") (3 or more samples in a row at full scale), marked above the spectrogram."
            : " No clipped stretches."
        if let c = onlyChannel { s += " Long file: channel \(c + 1) only." }
        return s
    }

    /// Scans `frames` samples of each plane; `offset` is added to the clip positions.
    mutating func scan(_ planes: [UnsafeMutablePointer<Float>], frames: Int, offset: Int = 0) {
        let full: Float = 0.9995
        var found: [Int] = []
        for plane in planes {
            var m: Float = 0
            vDSP_maxmgv(plane, 1, &m, vDSP_Length(frames))
            peak = max(peak, m)
            guard m >= full else { continue }
            var run = 0
            for i in 0..<frames {
                if abs(plane[i]) >= full {
                    run += 1
                    if run == 3 { found.append(offset + i - 2) }
                } else {
                    run = 0
                }
            }
        }
        // The same clip on several channels counts once: starts closer than 1 ms merge.
        found.sort()
        var last = -1_000_000
        for f in found where f - last > 48 {
            clipCount += 1
            if clips.count < 5000 { clips.append(f) }
            last = f
        }
    }
}

/// Desaturated state colours (Studio Matte §2).
enum StatusTone { case positive, caution, danger }
