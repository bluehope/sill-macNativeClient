import Foundation
import CoreText
import CoreVideo
import CoreGraphics

/// A deterministic, synthetic-only BGRA source for paired 5K transport tests.
/// No access to the desktop, window list, input, or user documents is needed.
final class LabRows {
    static let enabled = ProcessInfo.processInfo.environment["SILL_LAB_ROWS"] == "1"
    private let page: CGContext
    private var last = ""
    private var start = 0.0
    private let path: URL = {
        let env = ProcessInfo.processInfo.environment
        if env["SILL_TEST_LOOPBACK"] == "1", env["SILL_TEST_NO_SCREEN"] == "1",
           let dir = env["SILL_TEST_REMOTE_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir).appendingPathComponent("signal")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/SillVideo-7475/signal")
    }()

    init?(width: Int, height: Int) {
        guard width <= 5120, height <= 2880,
              let image = CGContext(data:nil,width:width,height:height+576,bitsPerComponent:8,bytesPerRow:width*4,
                                    space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                    bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }
        page = image
        image.setFillColor(red:0.07,green:0.11,blue:0.16,alpha:1)
        image.fill(CGRect(x:0,y:0,width:width,height:height+576))
        let font = CTFontCreateWithName("Menlo" as CFString,28,nil)
        for i in 0..<96 {
            for j in 0..<4 {
                let n = 4*i+j
                let text = String(format:"%04d  let detail = grid[%03d] + viewport.width * 0.5 // 5K | 한글 텍스트",n,n%37)
                let color = [(1.0,1.0,1.0),(0.2,0.9,1.0),(1.0,0.5,0.1),(1.0,0.25,0.4),(0.9,0.9,0.9)][(i+j)%5]
                let line = NSAttributedString(string:text, attributes:[
                    NSAttributedString.Key(kCTFontAttributeName as String):font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                        CGColor(red:color.0,green:color.1,blue:color.2,alpha:1)])
                image.textPosition = CGPoint(x:1280*j+8,y:36*i+8)
                CTLineDraw(CTLineCreateWithAttributedString(line),image)
            }
        }
    }

    func fill(_ buffer: CVPixelBuffer) -> Bool {
        let signal = (try? String(contentsOf:path,encoding:.utf8)) ?? "idle"
        let now = ProcessInfo.processInfo.systemUptime
        if last != signal { last = signal; start = now }
        let moving = signal.hasPrefix("run")
        guard moving || now-start < 0.12, let src = page.data else { return false }
        let row = moving ? (Int((now-start)*1920) % 544) : 0
        guard CVPixelBufferLockBaseAddress(buffer,[]) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer,[]) }
        guard let target = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<CVPixelBufferGetHeight(buffer) {
            memcpy(target+y*stride,src+(row+y)*page.bytesPerRow,page.bytesPerRow)
        }
        return true
    }
}
