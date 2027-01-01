import Foundation
import CoreVideo

/// Lab-only, top-left 672 x 12 pixels of the generated document. No wire changes.
/// A sync byte, 16-bit encoder generation, 24-bit capture number and checksum.
/// Read luma at the centre of each cell. Unknown decoder outputs fail closed.
public enum LabMarker {
    private static let cell = 12
    private static let width = 56 * cell

    private static func pattern(_ id: UInt64) -> UInt64 {
        let body = (UInt64(0xa6) << 40) | id
        var check: UInt64 = 0
        for byte in 0..<6 { check = (check * 31 + ((body >> (8 * byte)) & 255)) & 255 }
        return (body << 8) | check
    }

    public static func draw(_ id: UInt64, in image: CVPixelBuffer) {
        guard id > 0, id < 1 << 40, CVPixelBufferGetWidth(image) >= width, CVPixelBufferGetHeight(image) >= cell,
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(image, []) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return }
        let stride = CVPixelBufferGetBytesPerRow(image)
        let code = pattern(id)
        for y in 0..<cell {
            let row = (base + y * stride).assumingMemoryBound(to: UInt32.self)
            for x in 0..<56 {
                let value: UInt32 = (code >> x) & 1 == 1 ? 0xffefefef : 0xff101010
                for dx in 0..<cell { row[x * cell + dx] = value }
            }
        }
    }

    public static func read(_ image: CVPixelBuffer) -> UInt64? {
        guard CVPixelBufferGetWidth(image) >= width, CVPixelBufferGetHeight(image) >= cell,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let bytes: Int
        let offset: Int
        switch CVPixelBufferGetPixelFormatType(image) {
        case kCVPixelFormatType_32BGRA: bytes = 4; offset = 1
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_444YpCbCr8BiPlanarFullRange, kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange:
            bytes = 1; offset = 0
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarFullRange, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_444YpCbCr10BiPlanarFullRange, kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange:
            bytes = 2; offset = 1
        default: return nil
        }
        let planar = CVPixelBufferIsPlanar(image)
        let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(image,0) : CVPixelBufferGetBytesPerRow(image)
        guard stride >= width * bytes,
              let base = planar ? CVPixelBufferGetBaseAddressOfPlane(image,0) : CVPixelBufferGetBaseAddress(image)
        else { return nil }
        let row = (base + (cell / 2) * stride).assumingMemoryBound(to: UInt8.self)
        var code: UInt64 = 0
        for x in 0..<56 {
            let v = row[(x * cell + cell / 2) * bytes + offset]
            guard v < 90 || v > 165 else { return nil }
            if v > 165 { code |= 1 << x }
        }
        let id = (code >> 8) & 0xffffffffff
        return id > 0 && code == pattern(id) ? id : nil
    }
}
