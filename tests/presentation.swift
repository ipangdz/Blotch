import AppKit

func picture(_ name: String) throws -> NSBitmapImageRep {
    let url = URL(fileURLWithPath: ".build/evidence/\(name).png")
    return NSBitmapImageRep(data: try Data(contentsOf: url))!
}
var failed = false
for style in CommandLine.arguments.dropFirst() {
    let first = try picture("\(style)-before")
    let focused = try picture("\(style)-after")
    precondition(first.pixelsWide == focused.pixelsWide && first.pixelsHigh == focused.pixelsHigh)
    func light(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) -> Double {
        let c = image.colorAt(x:x,y:y)!.usingColorSpace(.sRGB)!
        return (c.redComponent + c.greenComponent + c.blueComponent) / 3
    }
    // Top interior and lower edge of the note. Exclude the caret and title.
    var delta = [Double]()
    let s = Double(first.pixelsWide) / 432
    for y in stride(from: 88, to: 249, by: 3) {
        for x in stride(from: 42, to: 415, by: 3) {
            let col = Int(Double(x)*s), row = Int(Double(y)*s)
            delta.append(abs(light(first,col,row) - light(focused,col,row)))
        }
    }
    let mean = delta.reduce(0,+)/Double(delta.count)
    let peak = delta.sorted()[delta.count * 95/100]
    let ok = mean < 0.015 && peak < 0.04
    print(ok ? "PASS" : "FAIL", style, "focus mean / p95 brightness change", mean, peak)
    if !ok { failed = true }
}
exit(failed ? 1 : 0)
