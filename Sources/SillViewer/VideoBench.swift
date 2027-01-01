import AppKit
import AVFoundation
import CoreImage
import MacViewerKit
import StreamProtocol

/// Only the named synthetic document is routed to the probe. No input forwarding.
@MainActor
final class VideoBench: NSObject {
    private let window = NSWindow(contentRect: NSRect(x:80,y:80,width:1088,height:612),
                                  styleMask:[.titled,.closable],backing:.buffered,defer:false)
    private let picture = PictureView(frame: NSRect(x:0,y:0,width:1088,height:612))
    private let context = CIContext()
    private var session: ViewerSession!
    private var last = "", surface: UInt32 = 0
    private var patch: TextPatch?
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var lastState: Bool?
    private var marker: UInt64?
    private var lastObservation = 0.0
    private var lastLockCheck = 0.0
    private let trace = ProcessInfo.processInfo.environment["SILL_LAB_TRACE"] == "1"
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func run() {
        setbuf(stdout, nil)
        activity = ProcessInfo.processInfo.beginActivity(options:[.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                         reason:"Measure synthetic 5K video reception")
        guard let host = readLine(), let port = readLine(), port == "7475", let code = readLine(),
              let address = Destination(host: host, port: port) else { exit(2) }
        window.isReleasedWhenClosed = false
        window.title = "Sill 7475 • synthetic document"
        window.contentView = picture
        window.orderFrontRegardless()
        session = ViewerSession(address: address, store: PairingStore(memoryOnly:true),
                                sink: VideoSink(renderer: picture.video.sampleBufferRenderer)) { [weak self] event in
            DispatchQueue.main.async { self?.receive(event) }
        }
        session.measureFrames = true
        session.syntheticDocument = CommandLine.arguments.contains("--synthetic-document")
        session.fit(Viewport(width:2560,height:1440,scale:nil,localCursor:true,fps:60))
        session.start(code: code)
        timer = Timer.scheduledTimer(timeInterval:1/90,target:self,selector:#selector(tick),userInfo:nil,repeats:true)
    }

    private func receive(_ event: ViewerSession.Event) {
        switch event {
        case .windowVideo(_, let w, let h):
            picture.frameSize = CGSize(width:w,height:h)
            print("size",now,w,h)
        case .settings(let s):
            print("settings",now,s.settings.captureScale,s.settings.bitrate,s.settings.maxFPS)
        case .color(let c): print("color",now,c?.rawValue ?? "unknown")
        case .detail(_, let p):
            patch = p
            picture.showDetail(p)
            if let p { print("overlay",now,p.region.x,p.region.y) }
        case .ended(let reason): print("ended",reason); exit(3)
        case .paired: print("paired",now)
        case .retrying: print("retry",now)
        default: break
        }
    }

    // Hardware may expose a packed or compressed surface. Convert only the
    // synthetic marker strip, never the full 5K frame or a real user window.
    private lazy var strip: CVPixelBuffer? = {
        var result: CVPixelBuffer?
        CVPixelBufferCreate(nil, 672, 12, kCVPixelFormatType_32BGRA, nil, &result)
        return result
    }()
    private var lastFormat: OSType?
    private func observeMarker(_ pixel: CVPixelBuffer) -> UInt64? {
        let type = CVPixelBufferGetPixelFormatType(pixel)
        let direct = LabMarker.read(pixel)
        if lastFormat != type {
            print("format", now, type, direct != nil ? "cpu" : "strip")
            lastFormat = type
        }
        if let direct { return direct }
        guard let strip else { return nil }
        let frame = CIImage(cvPixelBuffer: pixel)
        let offset = frame.extent.height - 12
        let crop = frame.cropped(to: CGRect(x: 0, y: offset, width: 672, height: 12))
        context.render(crop.transformed(by: CGAffineTransform(translationX: 0, y: -offset)), to: strip)
        return LabMarker.read(strip)
    }

    @objc private func tick() {
        guard #available(macOS 14.4, *) else { exit(4) }
        if now - lastLockCheck >= 0.25 {
            lastLockCheck = now
            let locked = (CGSessionCopyCurrentDictionary() as? [String:Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
            if lastState != locked { print("locked",now,locked); lastState = locked }
        }
        let pixel = picture.video.sampleBufferRenderer.displayedPixelBuffer()
        if trace, session.syntheticDocument, let pixel {
            let observed = now
            if lastObservation > 0 && observed - lastObservation > 0.050 {
                print("pollGap",observed,observed - lastObservation)
            }
            lastObservation = observed
            let current = observeMarker(pixel)
            if marker != current {
                marker = current
                print("marked",observed,current ?? 0,CVPixelBufferGetPixelFormatType(pixel))
            }
        }
        if let pixel, let ref = CVPixelBufferGetIOSurface(pixel) {
            let id = IOSurfaceGetID(ref.takeUnretainedValue())
            if id != surface {
                surface = id
                print("buffer",now,CVPixelBufferGetWidth(pixel),CVPixelBufferGetHeight(pixel))
            }
        }
        guard let command = try? String(contentsOfFile:"in",encoding:.utf8), command != last else { return }
        last = command
        let args = command.split(whereSeparator:\.isWhitespace).map(String.init)
        guard let verb = args.first else { return }
        print("event",now,args.joined(separator:" "))
        if verb == "exit" { session.stop(); exit(0) }
        if verb == "config", args.count == 6, let c = StudioColor(rawValue: args[2]) {
            session.benchMode(c,text:args[3]=="1",ack:args[4]=="1",delay:Int(args[5]) ?? 0)
        }
        if verb == "save", args.count == 2, args[1].allSatisfy({ $0.isLetter || $0.isNumber }),
           let pixel, CVPixelBufferGetWidth(pixel)==5120, CVPixelBufferGetHeight(pixel)==2880 {
            let path = URL(fileURLWithPath:"raw/\(args[1])")
            var bytes = Data(count:Detail.byteCount)
            bytes.withUnsafeMutableBytes {
                context.render(CIImage(cvPixelBuffer:pixel), toBitmap:$0.baseAddress!,rowBytes:Detail.w*4,
                               bounds:CGRect(x:2176,y:1312,width:Detail.w,height:Detail.h),format:.BGRA8,colorSpace:Detail.rgb)
            }
            try? bytes.write(to:path.appendingPathExtension("bgra"))
            if let patch, patch.region.x == 2176, patch.region.y == 1312 {
                try? patch.bgra.write(to:path.appendingPathExtension("ref"))
            }
        }
    }
}
