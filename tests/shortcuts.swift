// Inspect rendered AppKit pixels, including transparent padding in source icons.
import AppKit

var failures = 0
func check(_ ok: Bool, _ text: String) {
    print(ok ? "PASS " : "FAIL ", text)
    if !ok { failures += 1 }
}

struct Shot {
    let bitmap: NSBitmapImageRep
    let scale: Int
    init(_ name: String) throws {
        let file = URL(fileURLWithPath: ".build/evidence/v57-\(name).png")
        bitmap = NSBitmapImageRep(data: try Data(contentsOf: file))!
        scale = bitmap.pixelsWide > 432 || (bitmap.pixelsHigh <= 72 && bitmap.pixelsHigh > 36) ? 2 : 1
    }
    func pixel(_ x: Int, _ y: Int) -> NSColor {
        bitmap.colorAt(x: x * scale, y: y * scale)!.usingColorSpace(.sRGB)!
    }
    func sameCover(_ other: Shot, _ x: Int, _ y: Int, _ size: Int) -> Bool {
        for i in 0..<size {
            for j in 0..<size where pixel(x+i,y+j) != other.pixel(x+i,y+j) { return false }
        }
        return pixel(x+size/2,y+size/2).redComponent > 0.1
    }
}

for mode in ["island", "notch"] {
    for shape in ["soft", "round"] {
        let shot = try Shot("\(shape)-\(mode)-small")
        let y = (shot.bitmap.pixelsHigh / shot.scale - 22) / 2
        let corner = shot.pixel(10, y+2).redComponent > 0.09
        let middle = shot.pixel(9, y+11).redComponent > 0.09 && shot.pixel(28, y+11).redComponent > 0.09
        check(corner == (shape == "soft") && middle, "\(mode) \(shape) small artwork clip")
    }
}
for (name, x, y, size) in [("large",20,60,112), ("player",20,16,72), ("karaoke",14,9,60)] {
    let soft = try Shot("soft-\(name)"), round = try Shot("round-\(name)")
    check(soft.sameCover(round, x, y, size), "\(name) artwork stays unchanged")
}
for name in ["youtube", "spotify", "apple", "favicon", "browser"] {
    let icon = try Shot("icon-\(name)")
    func lit(_ x: Int, _ y: Int) -> Bool {
        let c = icon.pixel(x, y)
        return max(c.redComponent,c.greenComponent,c.blueComponent) > 0.1
    }
    let width = (8..<30).filter { x in (7..<29).contains { lit(x,$0) } }.count
    let height = (7..<29).filter { y in (8..<30).contains { lit($0,y) } }.count
    check(width >= 21 && (name == "youtube" ? (14...17).contains(height) : height >= 21),
          "\(name) source fills its slot and keeps proportions")
}
for shape in ["soft", "round"] {
    let clips = try Shot("\(shape)-clipboard")
    let hover = (100..<138).filter { clips.pixel(60,$0).redComponent > 0.03 }
    check(hover.first == 102 && hover.last == 135 && hover.count == 34, "\(shape) balanced Clipboard hover")
}
let sample = try Shot("system-sample")
let progress = (32..<133).filter { sample.pixel($0,132).redComponent > 0.55 }.count
check((74...77).contains(progress), "75 percent CPU fills three quarters of the track")
let low = try Shot("system-low")
let yellow = low.pixel(181,212), red = low.pixel(380,212)
check(yellow.redComponent > 0.6 && yellow.greenComponent > 0.6 && yellow.blueComponent < 0.5 &&
      red.redComponent > 0.6 && red.greenComponent < 0.55, "20 and 10 percent battery warning colors")
exit(failures == 0 ? 0 : 1)
