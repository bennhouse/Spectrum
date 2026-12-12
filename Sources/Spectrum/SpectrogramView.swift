import AppKit
import SwiftUI

/// The spectrogram and everything around it, laid out like Spek's SpekSpectrogram::render: file
/// name and properties above, time ruler below, frequency ruler on the left, the palette with the
/// dB ruler on the right and the app name in the top right corner. Same measures; drawn with the
/// system fonts and the fixed Studio Matte greys (Theme.swift), so the saved PNG matches the app.
final class SpectrogramNSView: NSView {
    static let descFont = NSFont.systemFont(ofSize: 12)
    static let descLineH: CGFloat = ceil(descFont.ascender - descFont.descender)
    /// Spek's 60, plus one more line: the properties always have room for two lines, file or not.
    static let TPAD: CGFloat = 60 + descLineH, BPAD: CGFloat = 40
    /// Outer margin, the same on both sides: window edge to the frequency labels on the left,
    /// dB labels to the window edge on the right (Spek had 60 on the left and 90 on the right).
    static let MARGIN: CGFloat = 16
    static let rulerFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private static func labelWidth(_ s: String) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: rulerFont]).width)
    }
    /// Left: margin, the widest frequency label, the gap to the plot.
    static let LPAD: CGFloat = MARGIN + labelWidth("00 kHz") + 10
    /// Right: gap, palette bar, gap, the widest dB label, margin.
    static let RPAD: CGFloat = 10 + 10 + 10 + labelWidth("-140 dB") + MARGIN
    static let GAP: CGFloat = 10, RULER: CGFloat = 10

    var path: String? { didSet { needsDisplay = true } }
    var desc = "" { didSet { needsDisplay = true } }
    var duration = 0.0 { didSet { needsDisplay = true } }
    var sampleRate = 0 { didSet { needsDisplay = true } }
    var image: CGImage? { didSet { needsDisplay = true } }
    var palette = Palette.default { didSet { paletteImage = nil; needsDisplay = true } }
    var lower = -120 { didSet { needsDisplay = true } }
    var upper = 0 { didSet { needsDisplay = true } }
    var busy = false { didSet { needsDisplay = true } }
    /// The seconds and frequencies on screen (zoom, log axis).
    var timeRange: ClosedRange<Double>? { didSet { if timeRange != oldValue { needsDisplay = true } } }
    var freqView: FrequencyView? { didSet { if freqView != oldValue { needsDisplay = true } } }
    /// Values under the mouse come from here.
    var spectrogram: Spectrogram?
    var clips: [Int] = [] { didSet { if clips != oldValue { needsDisplay = true } } }
    var playhead: Double? { didSet { if playhead != oldValue { needsDisplay = true } } }

    var onColumns: ((Int) -> Void)?
    var onDrop: (([URL]) -> Void)?
    var onKey: ((Character) -> Void)?
    /// A drag over the plot: the seconds and/or frequencies to zoom to.
    var onZoom: ((ClosedRange<Double>?, ClosedRange<Double>?) -> Void)?
    /// A click on the plot places the cursor there; a double click plays from there.
    var onSeek: ((Double) -> Void)?
    var onPlayAt: ((Double) -> Void)?
    var onSpace: (() -> Void)?
    var onEscape: (() -> Void)?

    /// Set while the view is written to a PNG: no mouse readout, selection or playhead.
    var exporting = false
    private var hover: CGPoint? { didSet { needsDisplay = true } }
    private var dragStart: CGPoint?
    private var dragNow: CGPoint? { didSet { needsDisplay = true } }

    private var paletteImage: CGImage?
    private var dropHighlight = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
    }

    /// The plot's rectangle.
    var plotArea: CGRect {
        CGRect(x: Self.LPAD, y: Self.TPAD, width: bounds.width - Self.LPAD - Self.RPAD, height: bounds.height - Self.TPAD - Self.BPAD)
    }
    private var shownTime: ClosedRange<Double> { timeRange ?? 0...max(duration, 0.001) }
    private var shownFreq: FrequencyView { freqView ?? FrequencyView(low: 0, high: max(Double(sampleRate) / 2, 1), log: false) }
    private var hasPlot: Bool { path != nil && image != nil && duration > 0 && sampleRate > 0 }

    private func time(atX x: CGFloat) -> Double {
        let a = plotArea, t = shownTime
        return t.lowerBound + Double((x - a.minX) / a.width) * (t.upperBound - t.lowerBound)
    }
    private func x(atTime s: Double) -> CGFloat {
        let a = plotArea, t = shownTime
        return a.minX + CGFloat((s - t.lowerBound) / (t.upperBound - t.lowerBound)) * a.width
    }
    private func frequency(atY y: CGFloat) -> Double {
        let a = plotArea
        return shownFreq.frequency(Double((a.maxY - y) / a.height))
    }
    private func y(atFrequency f: Double) -> CGFloat {
        let a = plotArea
        return a.maxY - CGFloat(shownFreq.fraction(f)) * a.height
    }

    /// The level (dB) the spectrogram holds at a time and frequency, when that column is done.
    private func level(at t: Double, _ f: Double) -> Float? {
        guard let s = spectrogram, sampleRate > 0, s.to > s.from else { return nil }
        let frame = t * Double(sampleRate)
        let c = Int((frame - Double(s.from)) / Double(s.to - s.from) * Double(s.columns))
        guard c >= 0, c < s.columns, s.isDone(c) else { return nil }
        let b = Int((f / (Double(sampleRate) / 2) * Double(s.bands - 1)).rounded())
        guard b >= 0, b < s.bands else { return nil }
        return s.values[c * s.bands + b]
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        reportColumns()
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        reportColumns()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        reportColumns()
    }

    private var pendingColumns: DispatchWorkItem?
    /// One column per pixel of the spectrogram's width (Spek: one per point); reported a moment
    /// after a resize ends, so dragging the window doesn't restart the analysis at every step.
    private func reportColumns() {
        let scale = window?.backingScaleFactor ?? 2
        let n = max(0, Int(((bounds.width - Self.LPAD - Self.RPAD) * scale).rounded()))
        pendingColumns?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.onColumns?(n) }
        pendingColumns = item
        let live = inLiveResize
        DispatchQueue.main.asyncAfter(deadline: .now() + (live ? 0.15 : 0), execute: item)
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        reportColumns()
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let ch = event.characters?.first else { super.keyDown(with: event); return }
        if ch == " " { onSpace?(); return }
        if event.keyCode == 53 { onEscape?(); return }
        guard "cCfFlLpPsSuUwW".contains(ch) else { super.keyDown(with: event); return }
        onKey?(ch)
    }

    // MARK: Mouse: readout, drag to zoom, click to play

    override func cursorUpdate(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if hasPlot && plotArea.contains(p) { NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hover = hasPlot && plotArea.contains(p) ? p : nil
        cursorUpdate(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        dragStart = hasPlot && plotArea.contains(p) ? p : nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragStart != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        let a = plotArea
        dragNow = CGPoint(x: min(max(p.x, a.minX), a.maxX), y: min(max(p.y, a.minY), a.maxY))
        hover = a.contains(p) ? p : nil
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil; dragNow = nil }
        guard let s = dragStart else { return }
        guard let e = dragNow, abs(e.x - s.x) >= 6 || abs(e.y - s.y) >= 6 else {
            if event.clickCount >= 2 { onPlayAt?(time(atX: s.x)) } else { onSeek?(time(atX: s.x)) }
            return
        }
        // A mostly horizontal drag zooms time only, a mostly vertical one frequency only.
        let wide = abs(e.x - s.x) >= 6, tall = abs(e.y - s.y) >= 6
        let t = wide ? min(time(atX: s.x), time(atX: e.x))...max(time(atX: s.x), time(atX: e.x)) : nil
        let f = tall ? min(frequency(atY: s.y), frequency(atY: e.y))...max(frequency(atY: s.y), frequency(atY: e.y)) : nil
        onZoom?(t, f)
    }

    // MARK: Drop (one file, as Spek)

    // One file opens here; several files or a folder go to the batch window.
    private func droppedURLs(_ info: NSDraggingInfo) -> [URL]? {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        guard let urls, !urls.isEmpty else { return nil }
        return urls
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard droppedURLs(sender) != nil else { return [] }
        dropHighlight = true
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropHighlight = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHighlight = false
        guard let urls = droppedURLs(sender) else { return false }
        onDrop?(urls)
        return true
    }

    // MARK: Drawing

    private var fonts: (normal: NSFont, large: NSFont, small: NSFont) {
        (Self.descFont, .systemFont(ofSize: 13, weight: .semibold),
         Self.rulerFont)
    }

    override func draw(_ dirtyRect: NSRect) {
        render(in: bounds)
    }

    /// Draws the whole view; also used to save the PNG.
    func render(in b: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = b.width, h = b.height
        let LPAD = Self.LPAD, TPAD = Self.TPAD, RPAD = Self.RPAD, BPAD = Self.BPAD, GAP = Self.GAP, RULER = Self.RULER
        let f = fonts
        let primary = NSColor.matteStrong, secondary = NSColor.matteSoft
        func height(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender) }
        let normalH = height(f.normal), largeH = height(f.large), smallH = height(f.small)
        let area = CGRect(x: LPAD, y: TPAD, width: w - LPAD - RPAD, height: h - TPAD - BPAD)
        let radius: CGFloat = 6
        let interactive = !exporting

        // App name and version, top right.
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let nameAttrs: [NSAttributedString.Key: Any] = [.font: f.large, .foregroundColor: primary]
        let name = "Spectrum" as NSString
        let nameY = TPAD - 2 * GAP - 2 * normalH - largeH
        let nameW = ("Spectrum " as NSString).size(withAttributes: nameAttrs).width
        let versionAttrs: [NSAttributedString.Key: Any] = [.font: f.small, .foregroundColor: secondary]
        let blockW = nameW + (version as NSString).size(withAttributes: versionAttrs).width
        // Where Spek puts it, moved left when it would run past the window's edge.
        let nameX = min(w - RPAD + GAP, w - Self.MARGIN - blockW)
        name.draw(at: CGPoint(x: nameX, y: nameY), withAttributes: nameAttrs)
        (version as NSString).draw(at: CGPoint(x: nameX + nameW, y: nameY + largeH - smallH - 1), withAttributes: versionAttrs)

        guard area.width > 0, area.height > 0 else { return }

        // The spectrogram, in a rounded frame like the suite's panels.
        let frame = CGPath(roundedRect: area, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        ctx.addPath(frame); ctx.clip()
        // Background: the palette's lowest colour (silence), so an empty area reads as the plot.
        let low = palette.color(0)
        ctx.setFillColor(CGColor(srgbRed: CGFloat((low >> 16) & 0xFF) / 255, green: CGFloat((low >> 8) & 0xFF) / 255,
                                 blue: CGFloat(low & 0xFF) / 255, alpha: 1))
        ctx.fill(area)
        if let image, path != nil {
            ctx.interpolationQuality = .high
            // CGContext draws images bottom-up; flip for this flipped view.
            ctx.translateBy(x: 0, y: area.maxY + area.minY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: area)
        }
        ctx.restoreGState()
        if path == nil || image == nil {
            let hint = path == nil ? "Drop an audio file here, or press ⌘O" : (busy ? "" : desc)
            let para = NSMutableParagraphStyle(); para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [.font: f.normal, .foregroundColor: NSColor.matteQuiet, .paragraphStyle: para]
            let s = hint as NSString
            let sz = s.boundingRect(with: CGSize(width: area.width - 20, height: area.height), options: [.usesLineFragmentOrigin], attributes: attrs)
            s.draw(with: CGRect(x: area.minX + 10, y: area.midY - sz.height / 2, width: area.width - 20, height: sz.height),
                   options: [.usesLineFragmentOrigin], attributes: attrs)
        }
        // 1 pt `line` border; a dropped file lights it in `strong` (never the system blue).
        let inset: CGFloat = dropHighlight ? 1 : 0.5
        ctx.addPath(CGPath(roundedRect: area.insetBy(dx: inset, dy: inset), cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setStrokeColor((dropHighlight ? NSColor.matteStrong : NSColor.matteLine).cgColor)
        ctx.setLineWidth(dropHighlight ? 2 : 1)
        ctx.strokePath()

        if let path {
            // File name and properties.
            let nameStr = trim(path, font: f.large, width: min(area.width, nameX - GAP - LPAD), end: false)
            nameStr.draw(at: CGPoint(x: LPAD, y: nameY), withAttributes: [.font: f.large, .foregroundColor: primary])
            // Two lines at most, broken only after a comma, so no single property is split.
            let lines = Self.wrapAtCommas(desc, font: f.normal, width: area.width)
            for (i, line) in lines.enumerated() {
                let str = trim(line, font: f.normal, width: area.width, end: true)
                str.draw(at: CGPoint(x: LPAD, y: TPAD - GAP - CGFloat(2 - i) * normalH), withAttributes: [.font: f.normal, .foregroundColor: secondary])
            }
        }

        let rulerAttrs: [NSAttributedString.Key: Any] = [.font: f.small, .foregroundColor: secondary]
        ctx.setStrokeColor(NSColor.matteQuiet.cgColor)
        ctx.setLineWidth(1)
        if path != nil, image != nil, duration > 0 {
            // Milliseconds, so a zoomed stretch gets tenths and hundredths.
            let t = shownTime
            let lo = Int((t.lowerBound * 1000).rounded()), hi = Int((t.upperBound * 1000).rounded())
            let span = t.upperBound - t.lowerBound
            let decimals = span >= 30 ? 0 : (span >= 3 ? 1 : 2)
            let sample = decimals == 0 ? "00:00" : (decimals == 1 ? "00:00.0" : "00:00.00")
            Ruler(x: LPAD, y: h - BPAD, pos: .bottom, sample: sample,
                  factors: [10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000, 30000, 60000, 120000, 300000, 600000, 1200000, 1800000],
                  min: lo, max: hi, spacing: 1.5, scale: area.width / CGFloat(max(1, hi - lo)), offset: 0,
                  format: { Self.clock($0, decimals: decimals) }).draw(ctx, rulerAttrs)
        }
        if path != nil, image != nil, sampleRate > 0 {
            let fv = shownFreq
            let (f0, f1) = fv.drawn
            if fv.log {
                logRuler(ctx, rulerAttrs, f0, f1, area)
            } else {
                let lo = Int(f0.rounded()), hi = Int(f1.rounded())
                let span = hi - lo
                Ruler(x: LPAD, y: TPAD, pos: .left, sample: span >= 5000 ? "00 kHz" : "0.00 kHz",
                      factors: [10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000],
                      min: lo, max: hi, spacing: 3, scale: area.height / CGFloat(max(1, span)), offset: 0,
                      format: { Self.hertz($0, span: span) }).draw(ctx, rulerAttrs)
            }
        }

        // The palette and the dB ruler.
        let bar = CGRect(x: w - RPAD + GAP, y: TPAD, width: RULER, height: area.height)
        if paletteImage == nil { paletteImage = makePaletteImage() }
        if let paletteImage {
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 3, cornerHeight: 3, transform: nil)); ctx.clip()
            ctx.translateBy(x: 0, y: bar.maxY + bar.minY); ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(paletteImage, in: bar)
            ctx.restoreGState()
            ctx.addPath(CGPath(roundedRect: bar.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 3, cornerHeight: 3, transform: nil))
            ctx.setStrokeColor(NSColor.matteLine.cgColor); ctx.setLineWidth(1); ctx.strokePath()
        }
        ctx.setStrokeColor(NSColor.matteQuiet.cgColor)
        ctx.setLineWidth(1)
        Ruler(x: bar.maxX, y: TPAD, pos: .right, sample: "-00 dB", factors: [1, 2, 5, 10, 20, 50],
              min: -upper, max: -lower, spacing: 3, scale: area.height / CGFloat(lower - upper), offset: area.height,
              format: { "\(-$0) dB" }).draw(ctx, rulerAttrs)

        guard hasPlot, area.width > 0, area.height > 0 else { return }
        let t = shownTime
        // Clipped stretches: short marks just above the plot.
        if !clips.isEmpty, sampleRate > 0 {
            ctx.setFillColor(NSColor.matteDanger.cgColor)
            var lastX: CGFloat = -10
            for c in clips {
                let s = Double(c) / Double(sampleRate)
                guard s >= t.lowerBound, s <= t.upperBound else { continue }
                let x = (x(atTime: s) * 2).rounded() / 2
                if x - lastX < 1.5 { continue }
                ctx.fill(CGRect(x: x - 0.75, y: area.minY - 5, width: 1.5, height: 4))
                lastX = x
            }
        }
        guard interactive else { return }
        // Selection while dragging.
        if let s = dragStart, let e = dragNow {
            let wide = abs(e.x - s.x) >= 6, tall = abs(e.y - s.y) >= 6
            let r = CGRect(x: wide ? min(s.x, e.x) : area.minX, y: tall ? min(s.y, e.y) : area.minY,
                           width: wide ? abs(e.x - s.x) : area.width, height: tall ? abs(e.y - s.y) : area.height)
            ctx.setFillColor(NSColor(white: 1, alpha: 0.14).cgColor)
            ctx.fill(r)
            ctx.setStrokeColor(NSColor(white: 1, alpha: 0.8).cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
        }
        // Playhead: a 1 pt line with a small triangle on top.
        if let p = playhead, p >= t.lowerBound, p <= t.upperBound {
            let x = (x(atTime: p) * 2).rounded() / 2
            ctx.setFillColor(NSColor.matteStrong.cgColor)
            ctx.fill(CGRect(x: x - 0.5, y: area.minY, width: 1, height: area.height))
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x - 4.5, y: area.minY - 6))
            ctx.addLine(to: CGPoint(x: x + 4.5, y: area.minY - 6))
            ctx.addLine(to: CGPoint(x: x, y: area.minY))
            ctx.closePath()
            ctx.fillPath()
        }
        // Readout under the mouse: time, frequency and level, in a dark capsule.
        if let hp = hover, dragNow == nil {
            let s = time(atX: hp.x), f = frequency(atY: hp.y)
            // Three fields in columns of fixed width (from the widest value each can take), so the
            // capsule doesn't change size as the values change.
            let fields = [Self.clock(Int((s * 1000).rounded()), decimals: 2),
                          Self.hertz(Int(f.rounded()), span: 4999),
                          level(at: s, f).map { String(format: "%.0f dB", max($0, -199)) } ?? "– dB"]
            let samples = [duration >= 600 ? "00:00.00" : "0:00.00", "00.0 kHz", "-000 dB"]
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.matteStrong]
            let widths = samples.map { ceil(($0 as NSString).size(withAttributes: attrs).width) }
            let gap: CGFloat = 14
            let textH = ("0" as NSString).size(withAttributes: attrs).height
            let box = CGSize(width: widths.reduce(0, +) + gap * 2 + 20, height: 22)
            var o = CGPoint(x: hp.x + 14, y: hp.y + 14)
            if o.x + box.width > area.maxX { o.x = hp.x - 14 - box.width }
            if o.y + box.height > area.maxY { o.y = hp.y - 14 - box.height }
            let r = CGRect(origin: o, size: box)
            let path = CGPath(roundedRect: r, cornerWidth: 11, cornerHeight: 11, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(NSColor(white: 0.09, alpha: 0.9).cgColor)
            ctx.fillPath()
            ctx.addPath(CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 10.5, cornerHeight: 10.5, transform: nil))
            ctx.setStrokeColor(NSColor.matteLineStrong.cgColor)
            ctx.setLineWidth(1)
            ctx.strokePath()
            // Time on the left of its column, frequency and level on the right of theirs.
            var x = r.minX + 10
            for (i, field) in fields.enumerated() {
                let w = (field as NSString).size(withAttributes: attrs).width
                let fx = i == 0 ? x : x + widths[i] - w
                (field as NSString).draw(at: CGPoint(x: fx, y: r.midY - textH / 2), withAttributes: attrs)
                x += widths[i] + gap
            }
        }
    }

    /// Logarithmic frequency ruler: 1-2-5 steps (and 3), labels that would touch are left out.
    private func logRuler(_ ctx: CGContext, _ attrs: [NSAttributedString.Key: Any], _ f0: Double, _ f1: Double, _ area: CGRect) {
        let lineH = ("0" as NSString).size(withAttributes: attrs).height
        var placed: [CGFloat] = []
        func tick(_ f: Double, force: Bool) {
            let y = y(atFrequency: f)
            if !force, placed.contains(where: { abs($0 - y) < lineH * 1.6 }) { return }
            placed.append(y)
            let label = Self.hertz(Int(f.rounded()), span: f >= 1000 ? 5000 : 4999) as NSString
            let s = label.size(withAttributes: attrs)
            label.draw(at: CGPoint(x: area.minX - s.width - 10, y: y - s.height / 2), withAttributes: attrs)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: area.minX, y: y)); ctx.addLine(to: CGPoint(x: area.minX - 4, y: y))
            ctx.strokePath()
        }
        tick(f0, force: true)
        tick(f1, force: true)
        var decade = 10.0
        while decade < f1 {
            for m in [1.0, 2, 3, 5] {
                let f = decade * m
                if f > f0 * 1.02, f < f1 / 1.02 { tick(f, force: false) }
            }
            decade *= 10
        }
    }

    /// m:ss, with tenths or hundredths when zoomed in.
    static func clock(_ ms: Int, decimals: Int) -> String {
        let s = ms / 1000
        switch decimals {
        case 0: return String(format: "%d:%02d", s / 60, s % 60)
        case 1: return String(format: "%d:%02d.%d", s / 60, s % 60, (ms % 1000) / 100)
        default: return String(format: "%d:%02d.%02d", s / 60, s % 60, (ms % 1000) / 10)
        }
    }

    /// kHz (whole when the span is wide), Hz below 1 kHz.
    static func hertz(_ hz: Int, span: Int) -> String {
        if span >= 5000 { return "\(Int((Double(hz) / 1000).rounded())) kHz" }
        if hz < 1000 { return "\(hz) Hz" }
        return String(format: span >= 500 ? "%.1f kHz" : "%.2f kHz", Double(hz) / 1000)
    }

    private func makePaletteImage() -> CGImage? {
        let n = 512
        var px = palette.table(n).reversed().map { $0 }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let data = px.withUnsafeMutableBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: 1, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Spek's trim(): shortens `s` with "..." so it fits in `width`, keeping the start or the end.
    /// Splits the properties line after commas: as many whole items on the first line as fit,
    /// the rest on the second. An item never breaks; one wider than the view is cut with "…".
    static func wrapAtCommas(_ s: String, font: NSFont, width: CGFloat) -> [String] {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        func wd(_ t: String) -> CGFloat { (t as NSString).size(withAttributes: attrs).width }
        if wd(s) <= width { return [s] }
        let parts = s.components(separatedBy: ", ")
        var first = parts[0], i = 1
        while i < parts.count, wd(first + ", " + parts[i] + ",") <= width { first += ", " + parts[i]; i += 1 }
        if i == parts.count { return [first] }
        return [first + ",", parts[i...].joined(separator: ", ")]
    }

    private func trim(_ s: String, font: NSFont, width: CGFloat, end: Bool) -> NSString {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        func wd(_ t: String) -> CGFloat { (t as NSString).size(withAttributes: attrs).width }
        if width <= 0 { return "" }
        if wd(s) <= width { return s as NSString }
        let chars = Array(s)
        var i = 0, k = chars.count
        while k - i > 1 {
            let j = (i + k) / 2
            let t = end ? String(chars[..<j]) + "…" : "…" + String(chars[j...])
            if end != (wd(t) > width) { i = j } else { k = j }
        }
        return (end ? String(chars[..<i]) + "…" : "…" + String(chars[k...])) as NSString
    }
}

/// Spek's SpekRuler: picks the first factor that leaves enough room between labels and draws
/// the ticks with their labels.
struct Ruler {
    enum Position { case top, right, bottom, left }
    let x: CGFloat, y: CGFloat, pos: Position, sample: String, factors: [Int]
    let min: Int, max: Int, spacing: CGFloat, scale: CGFloat, offset: CGFloat
    let format: (Int) -> String

    func draw(_ ctx: CGContext, _ attrs: [NSAttributedString.Key: Any]) {
        let size = (sample as NSString).size(withAttributes: attrs)
        let len = pos == .top || pos == .bottom ? size.width : size.height
        var factor = 0
        for f in factors where abs(scale * CGFloat(f)) >= spacing * len { factor = f; break }
        tick(ctx, attrs, min)
        tick(ctx, attrs, max)
        if factor > 0 {
            // Ticks on round values (multiples of the factor), clear of both ends.
            var t = (min / factor + 1) * factor
            while t < max {
                if abs(scale * CGFloat(max - t)) < len * 1.2 { break }
                if abs(scale * CGFloat(t - min)) >= len * 1.2 { tick(ctx, attrs, t) }
                t += factor
            }
        }
    }

    private func tick(_ ctx: CGContext, _ attrs: [NSAttributedString.Key: Any], _ t: Int) {
        let GAP: CGFloat = 10, LEN: CGFloat = 4
        let label = format(t) as NSString
        let value = pos == .top || pos == .bottom ? t : max + min - t
        let p = offset + scale * CGFloat(value - min)
        let s = label.size(withAttributes: attrs)
        switch pos {
        case .top: label.draw(at: CGPoint(x: x + p - s.width / 2, y: y - GAP - s.height), withAttributes: attrs)
        case .right: label.draw(at: CGPoint(x: x + GAP, y: y + p - s.height / 2), withAttributes: attrs)
        case .bottom: label.draw(at: CGPoint(x: x + p - s.width / 2, y: y + GAP - 2), withAttributes: attrs)
        case .left: label.draw(at: CGPoint(x: x - s.width - GAP, y: y + p - s.height / 2), withAttributes: attrs)
        }
        ctx.beginPath()
        switch pos {
        case .top: ctx.move(to: CGPoint(x: x + p, y: y)); ctx.addLine(to: CGPoint(x: x + p, y: y - LEN))
        case .right: ctx.move(to: CGPoint(x: x, y: y + p)); ctx.addLine(to: CGPoint(x: x + LEN, y: y + p))
        case .bottom: ctx.move(to: CGPoint(x: x + p, y: y)); ctx.addLine(to: CGPoint(x: x + p, y: y + LEN))
        case .left: ctx.move(to: CGPoint(x: x, y: y + p)); ctx.addLine(to: CGPoint(x: x - LEN, y: y + p))
        }
        ctx.strokePath()
    }
}

struct SpectrogramView: NSViewRepresentable {
    @ObservedObject var model: Model

    func makeNSView(context: Context) -> SpectrogramNSView {
        let v = SpectrogramNSView()
        v.onColumns = { n in Task { @MainActor in model.setColumns(n) } }
        v.onDrop = { urls in Task { @MainActor in Actions.open(urls) } }
        v.onKey = { k in Task { @MainActor in model.key(k) } }
        v.onZoom = { t, f in Task { @MainActor in model.zoom(time: t, freq: f) } }
        v.onSeek = { s in Task { @MainActor in model.placeCursor(s) } }
        v.onPlayAt = { s in Task { @MainActor in model.play(at: s) } }
        v.onSpace = { Task { @MainActor in model.playPause() } }
        v.onEscape = { Task { @MainActor in model.escape() } }
        MainView.current = v
        return v
    }

    func updateNSView(_ v: SpectrogramNSView, context: Context) {
        v.path = model.path
        v.desc = model.desc
        v.duration = model.duration
        v.sampleRate = model.sampleRate
        v.image = model.image
        v.palette = model.palette
        v.lower = model.lower
        v.upper = model.upper
        v.busy = model.busy
        v.timeRange = model.timeRange
        v.freqView = model.frequencyView
        v.spectrogram = model.spectrogram
        v.clips = model.levels?.clips ?? []
        v.window?.invalidateCursorRects(for: v)
    }
}

@MainActor
enum MainView {
    static weak var current: SpectrogramNSView?
}
