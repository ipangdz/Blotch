// Inspect only the leading icon, away from the title and audio levels.
import AppKit

struct Ink {
    var red = 0, blue = 0, white = 0, green = 0, light = 0

    init(_ name: String) {
        let file = URL(fileURLWithPath: ".build/evidence/media-\(name).png")
        let image = NSBitmapImageRep(data: try! Data(contentsOf: file))!
        let scale = max(1, image.pixelsHigh / 32)
        for x in 6 * scale ..< 33 * scale {
            for y in 0 ..< image.pixelsHigh {
                guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      c.alphaComponent > 0.6 else { continue }
                let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
                if r > 0.7 && g < 0.3 && b < 0.45 { red += 1 }
                if b > 0.7 && r < 0.3 && g < 0.7 { blue += 1 }
                if g > 0.6 && r < 0.4 && b < 0.6 { green += 1 }
                if min(r, g, b) > 0.85 { white += 1 }
                if min(r, g, b) > 0.55 { light += 1 }
            }
        }
    }
}
let idle = Ink("idle")
precondition(idle.red > 20 && idle.white == 0, "Missing idle mark")
for name in ["youtube", "paused"] {
    let icon = Ink(name)
    precondition(icon.red > 70 && icon.white > 4, "YouTube play mark missing in \(name)")
}
for name in ["favicon", "favicon-notch"] {
    let icon = Ink(name)
    precondition(icon.blue > 70 && icon.red == 0, "Favicon missing in \(name)")
}
precondition(Ink("spotify").green > 70, "Missing Spotify icon")
let apple = Ink("apple")
precondition(apple.light > 20 || apple.red > 80, "Missing Apple Music icon")
let note = Ink("unknown")
precondition(note.light > 8 && note.red == 0, "Missing neutral note on untitled audio")
print("PASS  native panel icons for idle, YouTube, pause, Spotify, Apple Music, browser favicon and unknown audio")
