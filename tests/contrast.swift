// Sample the actual composite over the test window, not a transparent snapshot.
// Report the contrast of solid ink against the background surrounding each glyph.
import AppKit

var failures = 0
func linear(_ x: CGFloat) -> Double {
    x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
}

func verify(_ name: String, _ state: String) throws {
    let url = URL(fileURLWithPath: ".build/evidence/contrast-\(name)-\(state).png")
    let image = NSBitmapImageRep(data: try Data(contentsOf: url))!
    let power = ["full", "low", "critical"].contains(state)
    let compact = state.hasPrefix("compact") || power
    let notes = state == "note" || state == "edit"
    let darkInk = power || ["pale", "white", "gray", "note", "compact", "compact-white", "compact-auto"].contains(state)
    let scale = compact ? Double(image.pixelsHigh) / (name.hasSuffix("notch") ? 34 : 36)
                        : Double(image.pixelsWide) / 432
    let top = compact ? 0 : Int(round(Double(image.pixelsHigh) / scale)) - (notes ? 264 : 192)
    var results = [String]()
    func region(_ label: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int, minRatio: Double = 4.5) {
        var values = [Double]()
        for row in Int(Double(top+y)*scale)..<Int(Double(top+y+h)*scale) {
            for col in Int(Double(x)*scale)..<Int(Double(x+w)*scale) {
                let c = image.colorAt(x: col, y: row)!.usingColorSpace(.sRGB)!
                values.append(0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent)
                              + 0.0722 * linear(c.blueComponent))
            }
        }
        values.sort()
        // Skip isolated outliers and sample the center of a solid stroke.
        let skip = max(1, Int(scale * scale))
        let field = values[values.count / 2]
        let dark = (field + 0.05) / (values[skip] + 0.05)
        let light = (values[values.count - 1 - skip] + 0.05) / (field + 0.05)
        let ratio = max(dark, light)
        results.append(String(format: "%@ %.2f", label, ratio))
        if (dark > light) != darkInk || ratio < minRatio {
            failures += 1
            print("FAIL", name, state, label, "contrast", ratio, "expected", minRatio)
        }
    }
    if power {
        region("icon", 9, 6, 26, 22, minRatio: 3)
        region("caption", 40, 7, 125, 19)
    } else if compact {
        region("title", 40, 7, 98, 19)
    } else if notes {
        region("title", 36, 14, 110, 28)
        region("body", 32, 70, 259, 24)
    } else {
        region("tab", 18, 14, 44, 27)
        region("inactive", 74, 14, 36, 27)
        region("close", 388, 16, 24, 24, minRatio: 3)
        region("title", 147, 60, 160, 24)
        region("artist", 147, 86, 172, 20)
        region("heart", 386, 59, 28, 24, minRatio: 3)
        region("progress", 150, 111, 80, 14, minRatio: 3)
        region("pause", 262, 136, 36, 30, minRatio: 3)
        region("elapsed", 146, 142, 34, 20)
        region("duration", 378, 142, 36, 20)
    }
    print(name, state, results.joined(separator: "  "))
}

let panels = ["clear-island", "clear-notch", "regular-island", "regular-notch"]
let cases = ["pale", "dark", "dim", "white", "gray", "note", "edit", "compact",
             "compact-dark", "compact-white", "compact-fixed", "compact-auto", "full", "low", "critical", "black"]
for name in panels {
    for state in cases { try verify(name, state) }
}
if failures != 0 { exit(1) }
print("PASS  automatic contrast in both glass styles, both shapes, Quick Notes and Black")
