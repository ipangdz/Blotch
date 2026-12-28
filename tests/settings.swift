// Inspect app window pixels. The effective appearance alone cannot detect
// a stale layer background left by the dark panel that invoked Settings.
import AppKit

private var failures = 0
func luminance(_ color: NSColor) -> Double {
    func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) +
        0.0722 * linear(color.blueComponent)
}
let root = URL(fileURLWithPath: ".build/evidence")
for (i, section) in ["appearance", "pages", "activities", "connections", "agents", "permissions", "shortcuts", "updates"].enumerated() {
    for theme in ["light", "dark"] {
        let name = "settings-\(section)-\(theme)"
        let data = try Data(contentsOf: root.appendingPathComponent("\(name).png"))
        let image = NSBitmapImageRep(data: data)!
        let scale = Double(image.pixelsWide) / 728
        let dark = theme == "dark"
        func check(_ label: String, _ x: Int, _ y: Int, _ width: Int, _ height: Int) {
            var values: [Double] = []
            for row in y..<(y + height) {
                for col in x..<(x + width) {
                    let color = image.colorAt(x: Int(Double(col) * scale), y: Int(Double(row) * scale))!
                    values.append(luminance(color.usingColorSpace(.sRGB)!))
                }
            }
            values.sort()
            let paper = values[values.count / 2]
            let ink = values[dark ? values.count * 99 / 100 : values.count / 100]
            let contrast = (max(ink, paper) + 0.05) / (min(ink, paper) + 0.05)
            let ok = (dark ? paper < 0.2 && ink > paper : paper > 0.56 && ink < paper) && contrast >= 4.5
            if !ok { failures += 1 }
            print(ok ? "PASS " : "FAIL ", name, label, String(format: "%.1f to 1", contrast))
        }
        check("title", 286, 12, 152, 32)
        check("sidebar", 49, 88 + i * 34, 102, 24)
        check("version", 20, 538, 95, 20)
        switch section {
        case "appearance":
            check("shape caption", 225, 157, 54, 22)
            check("material", 230, 221, 86, 26)
            check("wave selection", 475, 300, 58, 24)
        case "updates": check("version heading", 276, 82, 135, 28)
        case "agents":
            check("experimental badge", 351, 18, 94, 20)
            check("local connection", 231, 71, 161, 21)
        case "pages": check("page options", 231, 75, 116, 34)
        case "activities": check("group heading", 215, 60, 128, 27)
        case "permissions": check("summary", 216, 64, 160, 24)
        case "shortcuts":
            check("destination label", 232, 79, 132, 26)
            check("shortcut destination", 526, 79, 110, 26)
        default: check("switch caption", 231, 71, 161, 21)
        }
    }
}

// A small rounded square fills its corners more than a circular badge.
// All three controls must occupy the same 16 pt square in either appearance.
for theme in ["light", "dark"] {
    for (section, x, y) in [("appearance", 674, 168), ("pages", 429, 324), ("activities", 428, 116)] {
        let name = "settings-\(section)-\(theme)"
        let data = try Data(contentsOf: root.appendingPathComponent("\(name).png"))
        let image = NSBitmapImageRep(data: data)!
        let scale = Double(image.pixelsWide) / 728
        func selected(_ dx: Double, _ dy: Double) -> Bool {
            let color = image.colorAt(x: Int((Double(x) + dx) * scale),
                                      y: Int((Double(y) + dy) * scale))!.usingColorSpace(.sRGB)!
            return color.redComponent > 0.85 && color.greenComponent < 0.44 && color.blueComponent < 0.5
        }
        let corners = [-6.25, 6.25].allSatisfy { dx in [-6.25, 6.25].allSatisfy { selected(dx, $0) } }
        let edges = [-1.0, 1.0].allSatisfy { d in
            selected(7 * d, 0) && selected(0, 7 * d) && !selected(9 * d, 0) && !selected(0, 9 * d)
        }
        if !corners || !edges { failures += 1 }
        print(corners && edges ? "PASS " : "FAIL ", name, "consistent 16 pt selection mark")
    }
}
exit(failures == 0 ? 0 : 1)
