import AppKit
import AVFoundation
import MacViewerKit
import StreamProtocol

// Run only via the isolated Studio trial. Never save a pairing, an image or a window name.
setbuf(stdout, nil)
guard let host = readLine(), let code = readLine(), code.count == 12,
      let destination = Destination(host: host, port: "7479") else { exit(2) }
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let layers = [AVSampleBufferDisplayLayer(), AVSampleBufferDisplayLayer()]
let sinks = layers.map { VideoSink(renderer: $0.sampleBufferRenderer) }
let panel = ViewportScreen(pixelWidth: 5120, pixelHeight: 2880, scale: 2, phone: false, hz: 60)
let fiveK = Picture.viewport(mode: .fiveK, pixels: CGSize(width: 5120, height: 2880), screen: panel, fps: 30)
var paired = false, capable = false, selected = false
var failure: String?
var viewer: ViewerSession!
var sideSize = CGSize.zero
var mainSize = CGSize.zero
let start = ProcessInfo.processInfo.systemUptime
func elapsed() -> Double { ProcessInfo.processInfo.systemUptime - start }
func record(_ line: String) { print(String(format: "%.3f", elapsed()), line) }
viewer = ViewerSession(address: destination, store: PairingStore(memoryOnly: true), sink: sinks[0]) { event in
    DispatchQueue.main.async {
        switch event {
        case .ready(let list):
            if list.locked == true || list.offConsole == true { failure = "locked" }
            capable = list.macSurfaces == true
            selected = list.active == .desktop && list.desktopVirtual != nil && list.desktopDisplay == list.desktopVirtual
        case .settings(let state): paired = state.sessionPaired == true
        case .video(let w, let h, let fps, let mb):
            mainSize = CGSize(width: w, height: h)
            record("main \(w)x\(h) fps=\(fps) Mbps=\(mb)")
        case .retrying, .ended: failure = "disconnected"
        default: break
        }
    }
}
viewer.configureServices(sound: false) { event in
    if case .surface(let surface, let size) = event, surface.slot == 1 {
        DispatchQueue.main.async {
            guard let size else { failure = "surface"; return }
            sideSize = size
            record("side \(Int(size.width))x\(Int(size.height))")
        }
    }
}

func wait(_ label: String, _ timeout: Double = 12, until ok: () -> Bool) {
    let deadline = elapsed() + timeout
    while failure == nil && elapsed() < deadline && !ok() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.04))
    }
    guard failure == nil && ok() else {
        record("FAIL " + (failure ?? label))
        viewer.stop()
        exit(3)
    }
    record("PASS " + label)
}

func delay(_ seconds: Double) {
    let until = elapsed() + seconds
    wait("hold", seconds + 1) { elapsed() >= until }
}

func decoded(_ channel: Int, _ expected: CGSize) -> Bool {
    let renderer = layers[channel].sampleBufferRenderer
    guard renderer.status == .rendering, let pixel = renderer.displayedPixelBuffer() else { return false }
    return CVPixelBufferGetWidth(pixel) == Int(expected.width) && CVPixelBufferGetHeight(pixel) == Int(expected.height)
}

let primary = CGSize(width: 5120, height: 2880)
viewer.fit(fiveK)
viewer.start(code: code)
wait("paired") { paired && capable }
viewer.useRetinaDesktop(fiveK)
wait("primary5K", 20) { selected && mainSize == primary && decoded(0, primary) }
viewer.attachDisplay(sinks[1], slot: 1)
let fourK = MacSurface(slot: 1, width: 3840, height: 2160)
func verify(_ spec: MacSurface, _ label: String) {
    sideSize = .zero
    viewer.requestSurfaces([spec])
    let expected = CGSize(width: spec.width, height: spec.height)
    wait(label) { selected && mainSize == primary && sideSize == expected && decoded(1, expected) && decoded(0, primary) }
    delay(1)
}
verify(fourK, "dual4K")
verify(fourK.fitted(to: CGSize(width: 2400, height: 1664))!, "fit")
var motion = fourK
motion.motion = true
verify(motion, "motion4K")
var hidden = motion
hidden.visible = false
viewer.requestSurfaces([hidden])
delay(1)
verify(motion, "resumed4K")
viewer.requestSurfaces([])
delay(1)
wait("primaryAfterRemoval") { selected && mainSize == primary && decoded(0, primary) }
viewer.stop()
record("complete")
