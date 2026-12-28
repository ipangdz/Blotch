// Sample the painted edges of native controls. Equal frames alone miss a
// rectangular focus ring, a stale hover background or an old field editor.
import AppKit

private var failures = 0
func check(_ ok: Bool, _ message: String) {
    print(ok ? "PASS " : "FAIL ", message)
    if !ok { failures += 1 }
}

struct Shot {
    let name: String
    let image: NSBitmapImageRep
    let scale: Double

    init(_ name: String, width: Double = 432) throws {
        self.name = name
        let file = URL(fileURLWithPath: ".build/evidence/v56-\(name).png")
        image = NSBitmapImageRep(data: try Data(contentsOf: file))!
        scale = Double(image.pixelsWide) / width
    }

    func color(_ x: Double, _ y: Double) -> NSColor {
        image.colorAt(x: Int(x * scale), y: Int(y * scale))!.usingColorSpace(.sRGB)!
    }

    // In these Black panels, a point 3 pt inside both edges lies within
    // the small Soft corner and outside a 28 or 32 pt capsule.
    func control(_ label: String, _ x: Double, _ y: Double, _ w: Double,
                 _ h: Double = 32, round: Bool) {
        func filled(_ x: Double, _ y: Double) -> Bool {
            let c = color(x, y)
            return c.alphaComponent > 0.5 && max(c.redComponent, c.greenComponent) > 0.03
        }
        let corners = [x + 3, x + w - 3].allSatisfy { col in
            [y + 3, y + h - 3].allSatisfy { filled(col, $0) == !round }
        }
        let edges = filled(x + 2, y + h / 2) && filled(x + w - 2, y + h / 2)
        check(edges && corners, "\(name) • \(label)")
    }

    // The glyph is 15 pt wide. Both cutouts must expose the same translucent
    // button background, with solid ink surrounding them on both sides.
    func quotes(dark: Bool, round: Bool) {
        let base = color(16, 6).alphaComponent
        let ink = [9.5, 21.5].allSatisfy { x in
            let c = color(x, 13.5)
            return c.alphaComponent > 0.8 && (dark ? c.redComponent > 0.8 : c.redComponent < 0.2)
        }
        let clear = [13.5, 17.5].allSatisfy { x in
            abs(color(x, 13.5).alphaComponent - base) < 0.18
        }
        check(ink && clear && base < 0.3, "\(name) • both quotation marks reveal the background")
        check(base > 0.06 && (color(5, 5).alphaComponent < 0.025) == round,
              "\(name) • hover or press follows Corners")
    }

    func checkmark(_ x: Double, _ y: Double) {
        func selected(_ dx: Double, _ dy: Double) -> Bool {
            let c = color(x + dx, y + dy)
            return c.redComponent > 0.85 && c.greenComponent < 0.44 && c.blueComponent < 0.5
        }
        let corners = [-6.5, 6.5].allSatisfy { dx in [-6.5, 6.5].allSatisfy { !selected(dx, $0) } }
        let edges = [-1.0, 1.0].allSatisfy { d in
            selected(7 * d, 0) && selected(0, 7 * d) && !selected(9 * d, 0) && !selected(0, 9 * d)
        }
        check(corners && edges, "\(name) • round 16 pt selection mark")
    }
}

for shape in ["island", "notch"] {
    for style in ["soft", "round"] {
        let base = "\(style)-\(shape)-"
        let round = style == "round"
        let tray = try Shot(base + "tray")
        tray.control("Detach hover", 322, 14, 28, 28, round: round)
        tray.control("Clear", 308, 60, 64, round: round)
        tray.control("Add", 380, 60, 32, round: round)
        try Shot(base + "basket", width: 332).control("Add", 248, 12, 32, round: round)
        try Shot(base + "player").control("Play hover", 192, 122, 48, 48, round: round)
        if shape == "island" {
            for state in ["press", "lyrics", "karaoke"] {
                for theme in ["light", "dark"] {
                    let button = try Shot(base + state + "-" + theme, width: 32)
                    button.quotes(dark: theme == "dark", round: round)
                }
            }
        }
        let clips = try Shot(base + "clips")
        clips.control("Search", 20, 60, 274, round: round)
        clips.control("Filter", 302, 60, 110, round: round)
        let question = try Shot(base + "question")
        question.control("First choice", 20, 188, 392, round: round)
        question.control("Second choice", 20, 228, 392, round: round)
        question.control("Composer", 20, 272, 308, round: round)
        question.control("Send", 336, 272, 76, round: round)
        let permission = try Shot(base + "permission")
        permission.control("Allow", 20, 144, 125, round: round)
        permission.control("Deny", 153, 144, 125, round: round)
        permission.control("Pass", 286, 144, 126, round: round)
        for action in ["search", "switched"] {
            let music = try Shot(base + action)
            let rounded = action == "search" ? round : !round
            music.control("Focused field", 20, 60, 292, round: rounded)
            music.control("Search", 320, 60, 92, round: rounded)
            music.control("Songs tab", 20, 104, 68, 28, round: rounded)
        }
    }
}
// The 1 pt focus stroke crosses this patch only at a Soft corner. Sample a
// straight section too so an empty snapshot can never pass as Fully Round.
for (name, round) in [("soft-lookup", false), ("round-lookup", true), ("back-to-soft", false)] {
    let settings = try Shot(name, width: 728)
    func focused(_ x: Double, _ y: Double) -> Bool {
        let c = settings.color(x, y)
        return c.redComponent - c.greenComponent > 0.18
    }
    let corner = [14.0, 15.0].contains { x in focused(x, 44) || focused(x, 45) }
    check(focused(12, 56) && corner == !round, "\(name) • Settings search focus stroke")
}
try Shot("round-settings", width: 728).checkmark(674, 168)
try Shot("round-pages", width: 728).checkmark(429, 324)
try Shot("round-activities", width: 728).checkmark(428, 116)
exit(failures == 0 ? 0 : 1)
