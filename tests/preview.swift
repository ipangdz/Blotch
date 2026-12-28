// Check the material in the composited screen image. The sampled row is
// inside the glass, above the label and beyond the artwork. A plain tinted
// fill loses the wallpaper detail in both previews.
import AppKit

guard #available(macOS 26, *),
      !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else {
    print("SKIP  Liquid Glass needs macOS 26 and transparency enabled.")
    exit(0)
}

let root = URL(fileURLWithPath: ".build/evidence")
func spread(_ name: String, _ welcome: Bool) throws -> Double {
    let data = try Data(contentsOf: root.appendingPathComponent(name + ".png"))
    guard let shot = NSBitmapImageRep(data: data) else { throw CocoaError(.fileReadCorruptFile) }
    let scale = shot.pixelsWide / (welcome ? 672 : 728)
    let row = (welcome ? 106 : 97) * scale
    let columns = welcome ? 213..<454 : 510..<634
    let pixels = columns.map { x in
        Double(shot.colorAt(x: x * scale, y: row)!.usingColorSpace(.sRGB)!.redComponent)
    }
    let mean = pixels.reduce(0, +) / Double(pixels.count)
    let variance = pixels.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(pixels.count)
    return sqrt(variance)
}

var failures = 0
for page in ["welcome", "settings"] {
    for light in ["", "-light"] {
        let name = page + light
        let liquid = try spread(name + "-liquid", page == "welcome")
        let clear = try spread(name + "-clear", page == "welcome")
        let distinct = clear > 0.03 && clear > liquid * 1.4
        print(distinct ? "PASS" : "FAIL", name, String(format: "Clear Glass %.3f, Liquid Glass %.3f", clear, liquid))
        if !distinct { failures += 1 }
    }
}
exit(failures == 0 ? 0 : 1)
