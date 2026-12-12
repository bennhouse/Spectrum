import AppKit
import SwiftUI

/// Analysis of many files at once: format, cut-off verdict, peak and clips, one row per file.
@MainActor
final class Batch: ObservableObject {
    static let shared = Batch()

    struct Row: Identifiable {
        let id = UUID()
        let url: URL
        var format = ""
        var verdict: Verdict?
        var levels: Levels?
        var error: String?
        var done = false
        var name: String { url.lastPathComponent }
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var running = false
    /// Opens the batch window from AppKit code (set by the main window, which has `openWindow`).
    var show: (() -> Void)?
    private var queue: [UUID] = []

    /// Adds the audio files among `urls` (folders are searched), then analyses them one by one.
    func add(_ urls: [URL]) {
        let files = Self.audioFiles(in: urls)
        guard !files.isEmpty else { NSSound.beep(); return }
        let known = Set(rows.map(\.url))
        for f in files where !known.contains(f) {
            let r = Row(url: f)
            rows.append(r)
            queue.append(r.id)
        }
        show?()
        if !running { next() }
    }

    /// Removes every row; the file being analysed now finishes and is dropped.
    func clear() {
        queue.removeAll()
        rows.removeAll()
    }

    private func next() {
        guard !queue.isEmpty else { running = false; return }
        running = true
        let id = queue.removeFirst()
        guard let url = rows.first(where: { $0.id == id })?.url else { next(); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.analyse(url)
            DispatchQueue.main.async {
                if let i = self.rows.firstIndex(where: { $0.id == id }) {
                    self.rows[i].format = result.format
                    self.rows[i].verdict = result.verdict
                    self.rows[i].levels = result.levels
                    self.rows[i].error = result.error
                    self.rows[i].done = true
                }
                self.next()
            }
        }
    }

    nonisolated static func audioFiles(in urls: [URL]) -> [URL] {
        var out: [URL] = []
        let exts = Set(Actions.audioExtensions)
        for u in urls {
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) else { continue }
            if dir.boolValue {
                let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
                var found: [URL] = []
                while let f = e?.nextObject() as? URL {
                    if exts.contains(f.pathExtension.lowercased()) { found.append(f) }
                }
                out += found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            } else {
                out.append(u)
            }
        }
        return out
    }

    /// Decodes the first stream (up to `Model.longFrames`) and judges it.
    nonisolated static func analyse(_ url: URL) -> (format: String, verdict: Verdict?, levels: Levels?, error: String?) {
        let info = Probe.run(url.path, stream: 0)
        if let e = info.error { return ("", nil, nil, e) }
        var format = info.codecName.hasPrefix("pcm_") ? "PCM" : (info.codec.components(separatedBy: " (").first ?? info.codec)
        if info.bitRate > 0, !Verdict.isLossless(info.codecName) { format += ", \(info.bitRate / 1000) kbps" }
        if info.sampleRate > 0 { format += String(format: ", %g kHz", Double(info.sampleRate) / 1000) }
        if info.bitsPerSample > 0 { format += ", \(info.bitsPerSample) bit" }
        let frames = min(Int(info.duration * Double(info.sampleRate)), Model.longFrames)
        guard frames > 0, info.channels > 0 else { return (format, nil, nil, "No audio") }
        let all = frames * info.channels <= 96_000_000
        let slices = frames > info.sampleRate * 20 ? min(8, Tools.performanceCores) : 1
        let pcm = PCM(frames: frames, channels: info.channels, kept: all ? Array(0..<info.channels) : [0], slices: slices,
                      base: 0, total: max(frames, Int(info.duration * Double(info.sampleRate))))
        Decoder().decode(path: url.path, stream: 0, info: info, into: pcm) {}
        let nyq = Double(info.sampleRate) / 2
        let verdict = Profile.from(plane: pcm.planes[0], frames: frames, nyquist: nyq).flatMap { Verdict.judge($0, codecName: info.codecName) }
        var levels = Levels()
        levels.scan(pcm.planes, frames: frames)
        return (format, verdict, levels, nil)
    }
}

struct BatchView: View {
    @ObservedObject private var batch = Batch.shared
    @State private var selection: Batch.Row.ID?

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                DragArea()
                Text("Batch Analysis")
                    .font(.system(size: TypeScale.body, weight: .medium))
                    .foregroundStyle(Color.soft)
                    .allowsHitTesting(false)
                HStack(spacing: 8) {
                    Spacer()
                    if batch.running {
                        ProgressView().controlSize(.small)
                        Text("\(batch.rows.filter(\.done).count) / \(batch.rows.count)")
                            .font(.system(size: TypeScale.small).monospacedDigit())
                            .foregroundStyle(Color.quiet)
                    }
                    IconButton(symbol: "plus", size: 28, symbolSize: 13, label: "Add Files or Folder…") { Actions.openBatch() }
                    IconButton(symbol: "trash", size: 28, symbolSize: 13, label: "Clear") { batch.clear() }
                        .disabled(batch.rows.isEmpty)
                }
                .padding(.trailing, 10)
            }
            .frame(height: WindowChrome.barHeight)
            Hairline()
            if batch.rows.isEmpty {
                Text("Drop files or folders on the spectrogram, or choose several in Open…")
                    .font(.system(size: TypeScale.body))
                    .foregroundStyle(Color.quiet)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(batch.rows, selection: $selection) {
                    TableColumn("File") { r in
                        Text(r.name).foregroundStyle(Color.strong).lineLimit(1).truncationMode(.middle).help(r.url.path)
                    }
                    .width(min: 140, ideal: 230)
                    TableColumn("Format") { r in
                        Text(r.error ?? r.format).foregroundStyle(r.error == nil ? Color.soft : Color.danger).lineLimit(1)
                    }
                    .width(min: 100, ideal: 160)
                    TableColumn("Spectrum") { r in
                        if let v = r.verdict {
                            StatusLabel(text: v.short, tone: v.tone).help(v.detail)
                        } else if !r.done {
                            Text("…").foregroundStyle(Color.quiet)
                        }
                    }
                    .width(min: 120, ideal: 160)
                    TableColumn("Level") { r in
                        if let l = r.levels {
                            StatusLabel(text: l.short, tone: l.tone).help(l.detail)
                        }
                    }
                    .width(min: 110, ideal: 180)
                }
                .font(.system(size: TypeScale.body).monospacedDigit())
                .alternatingRowBackgrounds(.disabled)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never, axes: .horizontal)
                .background(Color.page)
                .contextMenu(forSelectionType: Batch.Row.ID.self) { ids in
                    Button("Open in Spectrogram") { open(ids.first) }
                    Button("Show in Finder") {
                        let urls = batch.rows.filter { ids.contains($0.id) }.map(\.url)
                        NSWorkspace.shared.activateFileViewerSelecting(urls)
                    }
                } primaryAction: { ids in open(ids.first) }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(Color.page)
        .background(WindowHook(onWindow: { WindowChrome.configure($0) }, onFullScreen: { _ in }))
        .frame(minWidth: 620, minHeight: 260)
        .matteRoot()
    }

    private func open(_ id: Batch.Row.ID?) {
        guard let url = batch.rows.first(where: { $0.id == id })?.url else { return }
        Model.shared.open(url)
        Batch.shared.showMain?()
    }
}

/// Status dot and text, as in the badges (Studio Matte).
struct StatusLabel: View {
    let text: String
    let tone: StatusTone

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(tone.color).frame(width: 7, height: 7)
            Text(text).foregroundStyle(Color.strong).lineLimit(1)
        }
    }
}

/// Capsule badge in the top bar.
struct StatusBadge: View {
    let text: String
    let tone: StatusTone
    let detail: String

    var body: some View {
        StatusLabel(text: text, tone: tone)
            .font(.system(size: TypeScale.small, weight: .medium).monospacedDigit())
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(Capsule().fill(Color.raised))
            .overlay(Capsule().strokeBorder(Color.line, lineWidth: 1))
            .help(detail)
            .accessibilityElement(children: .combine)
            .accessibilityHint(detail)
    }
}

extension StatusTone {
    var color: Color {
        switch self {
        case .positive: .positive
        case .caution: .caution
        case .danger: .danger
        }
    }
}

extension Batch {
    /// Brings the main window forward (set by the main window).
    static var showMainHook: (() -> Void)?
    var showMain: (() -> Void)? { Self.showMainHook }
}
