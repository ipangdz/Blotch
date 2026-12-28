// Read AppKit's rendered buttons so a glass appearance change cannot silently
// turn the glyphs dark. Coordinates are in panel points, measured from the top.
import AppKit

func channel(_ x: CGFloat) -> Double {
    x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
}

for suffix in ["", "-pair", "-light", "-hover", "-pressed"] {
    let path = ".build/evidence/agent-permission\(suffix).png"
    let image = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: path)))!
    let scale = Double(image.pixelsWide) / 432
    func rgb(_ x: Int, _ y: Int) -> NSColor {
        image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
    }
    func luminance(_ c: NSColor) -> Double {
        0.2126 * channel(c.redComponent) + 0.7152 * channel(c.greenComponent) + 0.0722 * channel(c.blueComponent)
    }
    for i in 0...1 {
        let width = suffix.isEmpty ? 125 : 192
        let left = 20 + i * (width + 8)
        let mid = image.pixelsHigh - Int(36 * scale)
        let fill = rgb(Int(Double(left + 8) * scale), mid)
        precondition(i == 0 ? fill.greenComponent > fill.redComponent : fill.redComponent > fill.greenComponent)
        let center = left + width / 2
        let start = center - (i == 0 ? 48 : 33)
        var ratios = [Double]()
        for region in [start..<(start + 19), (start + 22)..<(left + width - 6)] {
            var peak = 0.0, white = 0
            for x in Int(Double(region.lowerBound)*scale)..<Int(Double(region.upperBound)*scale) {
                for y in (mid - Int(10*scale))..<(mid + Int(10*scale)) {
                    let c = rgb(x, y)
                    if min(c.redComponent, c.greenComponent, c.blueComponent) > 0.9 { white += 1 }
                    peak = max(peak, luminance(c))
                }
            }
            let contrast = (peak + 0.05) / (luminance(fill) + 0.05)
            precondition(white >= 4 && contrast >= 4.5, "\(path) \(i) \(region) white pixels \(white), contrast \(contrast)")
            ratios.append(contrast)
        }
        print("PASS  agent\(suffix) \(i == 0 ? "approve" : "deny") white icon and text, minimum contrast \(String(format: "%.2f", ratios.min()!))")
    }
}
