// Measure pixels in both panel shapes. A held tone must stay in one band.
import AppKit

let barCount = 9

struct Panel {
    let image: NSBitmapImageRep
    let scale: Double
    var width: Double { Double(image.pixelsWide) / scale }

    init(_ name: String, scale: Double? = nil) {
        let url = URL(fileURLWithPath: ".build/evidence/\(name).png")
        image = NSBitmapImageRep(data: try! Data(contentsOf: url))!
        self.scale = scale ?? Double(image.pixelsHigh) / 36
    }

    func redHeight(at x: Double, checkCenter: Bool = false) -> Double {
        let col = min(image.pixelsWide - 1, Int(x * scale))
        let rows = (0..<image.pixelsHigh).filter { y in
            guard let c = image.colorAt(x: col, y: y)?.usingColorSpace(.sRGB) else { return false }
            return c.alphaComponent > 0.25 && c.redComponent > 0.13 && c.redComponent - c.greenComponent > 0.09
        }
        guard let first = rows.first, let last = rows.last else { return 0 }
        if checkCenter {
            precondition(abs(Double(first + last + 1 - image.pixelsHigh)) <= 2, "Off-center bar at \(x)")
        }
        return Double(last - first + 1) / scale
    }

    var bars: [Double] {
        (0..<barCount).map { redHeight(at: width - 60 + (Double($0) + 0.5) * 46 / Double(barCount), checkCenter: true) }
    }
    var profile: [Double] {
        (0..<Int(46*scale)).map { redHeight(at: width - 60 + (Double($0)+0.5)/scale) }
    }
}

if CommandLine.arguments.contains("--output") {
    let bars = Panel("wave-untitled").bars
    print("External 320 Hz peak", bars.max()!, "pt")
    precondition(bars[3] > bars.suffix(3).max()! && bars[3] >= 4,
                 "Quiet output must visibly raise the same low-mid band without metadata")
    for style in ["dense", "bars", "contour"] {
        let values = Panel("output-\(style)").profile
        precondition(values.max()! >= 3 && Set(values).count >= 3, "Output must be visible in \(style)")
    }
    print("PASS  quiet Mac output visible with and without metadata")
    exit(0)
}

let quiet = Panel("wave-quiet"), loud = Panel("wave-strong")
let bass = Panel("wave-bass", scale: loud.scale).bars
let low = Panel("wave-low30").bars
let kick = Panel("wave-low63",scale:loud.scale).bars
print("30 Hz heights in points",low)
print("63 Hz heights in points",kick)
print("100 Hz heights in points", bass)
precondition(low[0] == low.max()! && low[0] > low[2] + 6, "Measured sub-bass can peak on the first bar")
precondition(kick[1] == kick.max()! && kick[1] > kick[2] + 3, "Bass peaks independently of sub-bass")
precondition(bass[2...3].max()! == bass.max()! && bass.max()! >= 12, "100 Hz must peak around bars 3 and 4")
precondition(bass[0] <= 5 && bass[0] < bass[1] && bass[1] < bass[2],
             "Bass must taper toward the left edge")
precondition(bass.suffix(5).max()! <= 3.5, "Bass cannot light up treble")
let silent = Panel("wave-silent")
for (label, values) in [("silence", silent.bars), ("soft", quiet.bars), ("strong", loud.bars)] {
    print(label, "heights in points", values)
}
precondition(silent.profile.max() == 0, "Silence clears every red pixel")
// A 320 Hz tone has one fixed position. Turning it up must not produce
// an advancing wall of tall bars from the right edge.
let held = Panel("wave-held"), high = Panel("wave-high")
for shot in [quiet, held, loud] {
    let heights = shot.bars
    precondition(heights[3] == heights.max()! &&
                 heights.suffix(4).max()! <= 3.5, "320 Hz must stay in the low-mid band")
}
precondition(zip(held.bars, loud.bars).allSatisfy { abs($0 - $1) <= 1 }, "Held tone moved")
precondition(high.bars[7] >= 8 && high.bars.prefix(6).max()! <= 3.5,
             "4800 Hz must activate only a high band")
print("PASS  tapered 100 Hz bass, stationary 320 Hz peak at two levels, distinct high band at 4800 Hz")
precondition(quiet.bars.max()! > silent.bars.max()!, "Soft sound must rise above silence")
precondition(loud.bars.max()! > quiet.bars.max()! + 4, "Same band must rise with volume")
for shape in ["notch", "island"] {
    for style in ["dense", "bars", "contour"] {
        let shot = Panel("silent-\(style)-\(shape)", scale: silent.scale)
        precondition(shot.profile.max() == 0, "Silence drew a line in \(style) \(shape)")
    }
    let paused = Panel(shape == "notch" ? "wave-paused-notch" : "wave-paused", scale: silent.scale)
    precondition(paused.profile.max() == 0, "Pause must remove the live signal")
    let row = paused.image.pixelsHigh / 2
    var strokes = 0
    var on = false
    for x in (paused.image.pixelsWide - Int(30 * paused.scale))..<(paused.image.pixelsWide - Int(10 * paused.scale)) {
        let color = paused.image.colorAt(x: x, y: row)?.usingColorSpace(.sRGB)
        let bright = (color?.greenComponent ?? 0) > 0.28
        if bright && !on { strokes += 1 }
        on = bright
    }
    precondition(strokes == 2, "Expected the two pause strokes on the right of \(shape)")
    print("PASS  \(shape) clears all three silent styles and shows pause only when paused")
}
var shapes = Set<[Double]>()
for style in ["dense", "bars", "contour"] {
    let island = Panel("\(style)-island")
    let notch = Panel("\(style)-notch", scale: island.scale)
    let samples = island.profile
    precondition(samples.max()! >= 8 && Set(samples).count > 3, "\(style) must show a changing signal")
    precondition(notch.profile == samples, "\(style) must preserve the measured envelope in both shapes")
    for panel in [island, notch] {
        precondition(panel.redHeight(at: 21) == 0, "Brand mark must stay hidden while audio is active")
        let hasNote = (12..<27).contains { x in
            (8..<26).contains { y in
                let c = panel.image.colorAt(x: Int(Double(x)*panel.scale), y: Int(Double(y)*panel.scale))!
                return c.usingColorSpace(.sRGB)!.greenComponent > 0.4
            }
        }
        precondition(hasNote, "Untitled audio must show the neutral note icon")
    }
    for x in 30..<39 {
        precondition(island.redHeight(at: Double(x)) == 0, "Icon and signal must be separated")
    }
    if style == "bars" {
        let peaks = island.bars
        let strokes = samples.split(separator: 0).map { Double($0.count) / island.scale }
        precondition(strokes.count == barCount && strokes.allSatisfy { (2.5...4.5).contains($0) },
                     "9 wide, separated bars expected")
        precondition(peaks.allSatisfy { $0 > 0 } && Set(peaks).count > 3, "Bars must follow the signal")
        print("Bar widths in points", strokes)
    }
    shapes.insert(samples)
    print("PASS  \(style) same audio in Notch and Island, separate audio icon")
}
precondition(shapes.count == 3, "All styles must be visually distinct")
print("PASS  real levels, centered bars, silence, pause and three distinct renderers")
