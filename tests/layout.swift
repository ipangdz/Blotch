// Check rendered ink, including the AppKit field editor. Frame equality alone
// cannot catch a high placeholder, a low symbol or a square input corner.
import AppKit

private var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "PASS " : "FAIL ", what)
    if !ok { failures += 1 }
}

struct Shot {
    let image: NSBitmapImageRep
    let scale: Double
    let name: String
    var height: Double { Double(image.pixelsHigh) / scale }
    init(_ name: String, width: Double = 432) {
        self.name = name
        let url = URL(fileURLWithPath: ".build/evidence/\(name).png")
        image = NSBitmapImageRep(data: try! Data(contentsOf: url))!
        scale = Double(image.pixelsWide) / width
    }

    func ink(_ x1: Int, _ x2: Int, _ y: Double, half: Double = 12, red: Bool = false) -> CGRect {
        var top = image.pixelsHigh, bottom = 0, left = image.pixelsWide, right = 0
        for row in Int((y-half)*scale)..<Int((y+half)*scale) {
            for col in Int(Double(x1)*scale)..<Int(Double(x2)*scale) {
                guard let c = image.colorAt(x: col, y: row)?.usingColorSpace(.deviceRGB),
                    c.alphaComponent > 0.5, (c.greenComponent > 0.32 || red && c.redComponent > 0.7),
                    c.redComponent > 0.32 else { continue }
                top = min(row, top)
                bottom = max(row+1, bottom)
                left = min(col, left)
                right = max(col+1, right)
            }
        }
        guard right > left, bottom > top else { return .null }
        return CGRect(x: Double(left)/scale, y: Double(top)/scale, width: Double(right-left)/scale, height: Double(bottom-top)/scale)
    }

    func corners(_ x: Int, _ y: Int) -> Int {
        var filled = 0
        for row in Int(Double(y)*scale)..<Int(Double(y+9)*scale) {
            for col in Int(Double(x)*scale)..<Int(Double(x+9)*scale) {
                if let c = image.colorAt(x: col, y: row)?.usingColorSpace(.deviceRGB),
                   c.redComponent > 0.026 { filled += 1 }
            }
        }
        return filled
    }
}

for name in ["search-youtube", "conversation", "reply", "focus-setup"] {
    let shot = Shot(name)
    let search = name.hasPrefix("search")
    let y = search ? 76.0 : shot.height - 36
    let timer = name == "focus-setup"
    let start = search ? 320 : timer ? 220 : 336
    let label = search ? 353 : timer ? 291 : 367
    let field = shot.ink(26, start-12, y)
    let symbol = shot.ink(start+3, label, y)
    let action = shot.ink(label, 408, y)
    let delta = [field, symbol, action].map { $0.midY - y }
    let shape = [20, start].map { shot.corners($0, Int(y)-16) }
    print("\(name) offsets in pt \(delta), corner pixels \(shape)")
    check(abs(field.minX-32) <= 1.5 && delta.allSatisfy { abs($0) <= 1.25 } && abs(symbol.midY-action.midY) <= 1,
          "\(name) text and icon centers")
    let area = shot.scale * shot.scale
    check(abs(shape[0]-shape[1]) <= Int(area*3) && shape.allSatisfy { (62...71).contains(Double($0)/area) },
          "\(name) field and action have matching 8 pt corners")
}
for name in ["conversation", "focus", "clipboard", "reply"] {
    let shot = Shot(name)
    let chevron = shot.ink(12, 34, 28)
    let heading = shot.ink(36, 298, 28)
    let gap = heading.minX-chevron.maxX
    print("\(name) back gap \(gap) pt, centers \(chevron.midY), \(heading.midY)")
    check((19...23).contains(gap) && abs(chevron.midY-heading.midY) <= 1.5, "\(name) back arrow and title")
}
let focus = Shot("focus")
let stop = focus.ink(153, 191, 160)
let label = focus.ink(193, 278, 160)
check(abs(stop.midY-label.midY) <= 1 && abs(stop.union(label).midX-216) <= 2, "stop icon and text centered as a group")
let home = Shot("home")
let header = [home.ink(16, 44, 28, red: true), home.ink(56, 103, 28), home.ink(110, 180, 28), home.ink(192, 230, 28)]
check(header.allSatisfy { abs($0.midY-28) <= 1.25 }, "navigation icon and labels centered")
for page in [home,Shot("empty"),Shot("tray")] {
    let mark = page.ink(16,44,28,red:true)
    let neutral = page.ink(16,44,28)
    check(!mark.isNull && mark.height <= 16 && mark.height >= 13 && neutral.isNull,
          "small red navigation mark on "+page.name)
}
let artTop = home.height - 132
let title = home.ink(146, 380, artTop+12)
let heart = home.ink(390, 411, artTop+12)
print("player center offsets in pt \(title.midY-artTop-12), \(heart.midY-artTop-12)")
check(abs(title.midY-heart.midY) <= 1, "heart aligned with track title")
let widgets = Shot("widgets")
for i in 0..<6 {
    let center = 104.0 + Double(i/3)*96.0
    let x = 84 + i%3 * 132
    let icon = widgets.ink(x-26, x+26, center-10, half:26)
    let title = widgets.ink(x-62, x+62, center+30)
    check(!icon.isNull && icon.maxY < title.minY && abs(title.midX-Double(x)) <= 2 &&
          abs(title.midY-(center+30)) <= 1.5, "widget \(i+1) label below artwork")
}
// Verify actual icon pixels. The percentage and the arrow remain neutral.
func indicator(_ name: String, _ expected: String, width: Double = 200) {
    let shot = Shot(name, width: width)
    var hits = 0
    for row in 0..<shot.image.pixelsHigh {
        for col in Int(10 * shot.scale)..<Int(34 * shot.scale) {
            guard let pixel = shot.image.colorAt(x: col, y: row)?.usingColorSpace(.sRGB) else { continue }
            let r = pixel.redComponent, g = pixel.greenComponent, b = pixel.blueComponent
            let hue = g > r + 0.20 && g > b + 0.15 ? "green"
                    : b > g + 0.12 && b > r + 0.20 ? "blue"
                    : r > 0.65 && g > 0.55 && b < 0.45 ? "yellow"
                    : r > g + 0.30 && r > b + 0.30 ? "red" : ""
            if hue == expected { hits += 1 }
        }
    }
    check(Double(hits) >= 12 * shot.scale * shot.scale, "\(name) has a \(expected) indicator")
}
for name in ["battery-full", "battery-charging", "battery-normal"] { indicator(name, "green") }
indicator("battery", "yellow")
indicator("battery-critical", "red")
indicator("volume", "blue")
indicator("brightness", "yellow")
indicator("request", "yellow", width: 288)
indicator("download-progress", "blue", width: 288)
indicator("download-complete", "green", width: 288)
exit(failures == 0 ? 0 : 1)
