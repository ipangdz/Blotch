// WebKit runs only a silent, generated clip and the packaged extension.
// Stand in for the extension API, keeping the real native host and framing.
import AppKit
import WebKit

let app = URL(fileURLWithPath: ProcessInfo.processInfo.environment["APP"] ?? ".build/tests/Blotch.app")
    .appendingPathComponent("Contents")
let process = Process()
process.executableURL = app.appendingPathComponent("MacOS/Blotch")
process.arguments = ["--probe", "--video-check"]
let host = Process(), input = Pipe(), output = Pipe()
host.executableURL = app.appendingPathComponent("MacOS/BrowserHost")
host.standardInput = input
host.standardOutput = output

final class Bridge: NSObject, WKScriptMessageHandler {
    var frames = 0
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let packet = message.body as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: packet), data.count <= 65536 else { return }
        if let image = packet["jpeg"] as? String, !image.isEmpty { frames += 1 }
        var size = UInt32(data.count).littleEndian
        var bytes = Data(bytes: &size, count: 4)
        bytes.append(data)
        try? input.fileHandleForWriting.write(contentsOf: bytes)
    }
}
let bridge = Bridge()
let application = NSApplication.shared
application.setActivationPolicy(.prohibited)
let configuration = WKWebViewConfiguration()
configuration.websiteDataStore = .nonPersistent()
configuration.mediaTypesRequiringUserActionForPlayback = []
configuration.userContentController.add(bridge, name: "host")
let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 360), configuration: configuration)
let viewport = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: false)
viewport.contentView = web
viewport.setFrameOrigin(NSPoint(x: -8000, y: -8000))
viewport.orderFrontRegardless()
let video = try Data(contentsOf: URL(fileURLWithPath: ".build/video-test.mp4")).base64EncodedString()
func script(_ name: String) throws -> String {
    try String(contentsOf: app.appendingPathComponent("Resources/Extension/\(name).js"), encoding: .utf8)
}
let document = """
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; media-src data:">
<title>Fractal Zoom</title>
<video playsinline autoplay loop src="data:video/mp4;base64,\(video)"></video>
<script>
let onControl, onMedia, onPage;
window.chrome = {runtime:{
    onMessage:{addListener:f=>onMedia=f},
    connectNative:()=>({onDisconnect:{addListener(){}}, onMessage:{addListener:f=>onControl=f},
        postMessage:m=>window.webkit.messageHandlers.host.postMessage(m)})},
    tabs:{onRemoved:{addListener(){}},sendMessage:(tab,m)=>onPage(m)}};
(() => {
\(try script("background"))
})();
window.chrome.runtime.onMessage.addListener = f=>onPage=f;
window.chrome.runtime.sendMessage = m=>onMedia(m,{tab:{id:1},frameId:0});
navigator.mediaSession.metadata = new MediaMetadata({title:'Fractal Zoom', artist:'Blotch Lab'});
\(try script("content"))
</script>
"""
try process.run()
defer {
    if host.isRunning { host.terminate() }
    if process.isRunning { process.terminate() }
}
let pid = process.processIdentifier
for _ in 0..<100 {
    if FileManager.default.fileExists(atPath:"/tmp/dev.blotch.app.\(pid).sock") { break }
    Thread.sleep(forTimeInterval: 0.05)
}
host.arguments = ["--fixture", String(pid)]
try host.run()
var buffer = Data()
output.fileHandleForReading.readabilityHandler = { file in
    let chunk = file.availableData
    if chunk.isEmpty { file.readabilityHandler = nil; return }
    DispatchQueue.main.async {
        buffer.append(chunk)
        while buffer.count >= 4 {
            let n = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian })
            guard buffer.count >= n+4 else { break }
            let message = String(decoding: buffer.dropFirst(4).prefix(n), as: UTF8.self)
            buffer = Data(buffer.dropFirst(4+n))
            web.evaluateJavaScript("onControl(\(message))")
        }
    }
}
web.loadHTMLString(document, baseURL:nil)
let timeout = Date(timeIntervalSinceNow:25)
while process.isRunning && timeout.timeIntervalSinceNow > 0 {
    RunLoop.current.run(until:Date(timeIntervalSinceNow:0.05))
}
if process.isRunning { process.terminate(); process.waitUntilExit() }
if host.isRunning { host.terminate() }
print("Browser frames relayed through native messaging", bridge.frames)
exit(process.terminationStatus == 0 && bridge.frames >= 3 ? 0 : 1)
