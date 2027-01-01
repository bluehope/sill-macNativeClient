#if DEBUG
import AppKit
import CoreVideo
import os

// Only dry-run loopback tests can construct this synthetic picture.
// No screen capture, first responder, CGEvent posting or character inspection.
final class SyntheticField: Sendable {
    static let shared: SyntheticField? = {
        let env = ProcessInfo.processInfo.environment
        guard env["SILL_TEST_LOOPBACK"] == "1", env["SILL_TEST_NO_SCREEN"] == "1",
              let kind = env["SILL_TEST_FIELD"], ["plain", "secure"].contains(kind) else { return nil }
        return SyntheticField()
    }()
    private let pixels = OSAllocatedUnfairLock(initialState: [UInt8](repeating: 235, count: 480 * 48))
    @MainActor private var count = 0
    @MainActor private lazy var field: NSTextField = {
        let rect = NSRect(x: 0, y: 0, width: 480, height: 48)
        let control: NSTextField = ProcessInfo.processInfo.environment["SILL_TEST_FIELD"] == "secure"
            ? NSSecureTextField(frame: rect) : NSTextField(frame: rect)
        control.isBordered = false
        control.isBezeled = false
        control.drawsBackground = false
        control.textColor = .black
        control.font = .monospacedSystemFont(ofSize: 32, weight: .bold)
        return control
    }()

    @MainActor func advance() {
        let arrival = ProcessInfo.processInfo.systemUptime
        count += 1
        guard count <= 16 else { print("FIELD overflow"); return }
        field.stringValue = String(repeating: "H", count: count)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 48,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 480 * 4, bitsPerPixel: 32), let context = NSGraphicsContext(bitmapImageRep: bitmap),
            let base = bitmap.bitmapData else { print("FIELD bitmapFailure"); return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        field.bounds.fill()
        field.cell?.draw(withFrame: field.bounds, in: field)
        NSGraphicsContext.restoreGraphicsState()
        var row = [UInt8](repeating: 235, count: 480 * 48)
        for i in row.indices { row[i] = UInt8(16 + Int(base[4 * i]) * 219 / 255) }
        pixels.withLock { [row] in $0 = row }
        print("FIELD", count, arrival, ProcessInfo.processInfo.systemUptime)
    }

    func draw(_ pb: CVPixelBuffer) {
        guard CVPixelBufferGetPlaneCount(pb) == 2, CVPixelBufferGetWidth(pb) == 480,
              CVPixelBufferGetHeight(pb) == 300, let plane = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let block = pixels.withLock { $0 }
        block.withUnsafeBytes { raw in
            for y in 0..<48 {
                memcpy(plane + (126 + y)*stride, raw.baseAddress! + y*480, 480)
            }
        }
    }
}
#endif
