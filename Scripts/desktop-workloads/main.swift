import Foundation
#if WITH_ENCODER
import CoreMedia
import CoreVideo
#endif

// An offline producer. Ticks are synthetic; render and encode durations are real.
// The JSON lines describe the source workload, never network or display FPS.
func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}
let usage = "run.sh [--case NAME] [--ticks 16...600] [--size WIDTHxHEIGHT] [--force-refresh] [--encode]"
var cases = Workload.allCases
var count = 32, width = 640, height = 360
var force = false
var encode = false
var args = CommandLine.arguments.dropFirst().makeIterator()
while let word = args.next() {
    switch word {
    case "--case":
        guard let name = args.next(), let item = Workload(rawValue: name) else { stop(usage) }
        cases = [item]
    case "--ticks":
        guard let value = args.next().flatMap(Int.init), (16...600).contains(value) else { stop(usage) }
        count = value
    case "--size":
        let pair = (args.next() ?? "").components(separatedBy: "x")
        guard pair.count == 2, let w = Int(pair[0]), let h = Int(pair[1]),
              (320...5120).contains(w), (180...2880).contains(h), w % 2 == 0, h % 2 == 0 else { stop(usage) }
        width = w
        height = h
    case "--force-refresh": force = true
    case "--encode": encode = true
    case "--help": print(usage); print(Workload.allCases.map(\.rawValue).joined(separator: " ")); exit(0)
    default: stop(usage)
    }
}

func now() -> Double { ProcessInfo.processInfo.systemUptime }
func p95(_ seconds: [Double]) -> Double {
    let i = Int(ceil(Double(seconds.count)*0.95)) - 1
    return seconds.sorted()[i] * 1000
}

#if WITH_ENCODER
// One in flight. The first frame of every size epoch must be a usable keyframe.
final class SoftwareFeed {
    private var encoder: CameraEncoder?
    private(set) var bytes = 0
    private(set) var keys = 0
    func push(_ frame: Data, _ scene: Scene, tick: Int) {
        let w = scene.width, h = scene.height
        let start = encoder?.width != w || encoder?.height != h
        if start {
            encoder?.flush()
            encoder = nil
            guard case .success(let e) = CameraEncoder.make(width: w, height: h, fps: 60,
                                                             bitrate: 8_000_000, software: true), !e.hardware
            else { stop("Software HEVC unavailable at \(w)x\(h)") }
            encoder = e
        }
        var value: CVPixelBuffer?
        guard let encoder,
              CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &value) == kCVReturnSuccess,
              let buffer = value, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess,
              let dst = CVPixelBufferGetBaseAddress(buffer) else { stop("No encoder input buffer") }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        frame.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            for row in 0..<h { memcpy(dst + stride * row, src.baseAddress! + w * 4 * row, w * 4) }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let ready = DispatchSemaphore(value: 0)
        var result: CameraEncoder.Output?
        let status = encoder.encode(buffer, pts: CMTime(value: Int64(tick), timescale: 60), keyframe: start) { status, output in
            if status == noErr { result = output }
            ready.signal()
        }
        guard status == noErr, ready.wait(timeout: .now() + 10) == .success,
              let sample = result, !sample.data.isEmpty,
              !start || (sample.keyframe && sample.parameterSets != nil)
        else { stop("Missing software HEVC frame or epoch keyframe at tick \(tick)") }
        bytes += sample.data.count
        if sample.keyframe { keys += 1 }
    }
}
#endif

for item in cases {
    var plan = RefreshPlan()
    var render = [Double](), compression = [Double]()
    var hidden = 0, hiddenDraws = 0, epochs = 0, pixels = 0
    var prior: Scene?
    #if WITH_ENCODER
    let feed = SoftwareFeed()
    #else
    if encode { stop("Use run.sh --encode to build with the software encoder") }
    #endif
    for tick in 0..<count {
        let scene = item.scene(tick: tick, count: count, width: width, height: height)
        if scene.width != prior?.width || scene.height != prior?.height { epochs += 1 }
        let covered = prior?.cover == 2 && scene.cover == 2
        if covered { hidden += 1 }
        prior = scene
        guard plan.refresh(scene) || force else { continue }
        if covered { hiddenDraws += 1 }
        autoreleasepool {
            let start = now()
            let frame = scene.pixels()
            render.append(now() - start)
            pixels += frame.count / 4
            #if WITH_ENCODER
            if encode {
                let began = now()
                feed.push(frame, scene, tick: tick)
                compression.append(now() - began)
            }
            #endif
        }
    }
    var line: [String: Any] = [
        "scenario": item.rawValue, "ticks": count, "width": width, "height": height, "forced": force,
        "refreshes": render.count, "skipped": count-render.count, "hiddenTicks": hidden,
        "hiddenRefreshes": hiddenDraws, "sizeEpochs": epochs, "pixels": pixels,
        "renderMs": render.reduce(0,+)*1000, "renderP95Ms": p95(render)
    ]
    #if WITH_ENCODER
    if encode {
        line["softwareHEVCBytes"] = feed.bytes
        line["keyframes"] = feed.keys
        line["encodeP95Ms"] = p95(compression)
        line["encodeMs"] = compression.reduce(0,+)*1000
    }
    #endif
    let json = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])
    print(String(decoding: json, as: UTF8.self))
}
