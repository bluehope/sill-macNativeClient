import CoreVideo
import Foundation
import StreamProtocol

enum Region {
  static func copy(_ buffer: CVPixelBuffer, _ a: Focus) -> Data? {
    var bytes = Data(count: Detail.size * 4)
    let ok = bytes.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
      rows(buffer, a) { index, row in
        memcpy(dst.baseAddress! + index, row, Detail.w * 4)
        return true
      }
    }
    return ok ? bytes : nil
  }
  static func compare(_ buffer: CVPixelBuffer, _ a: Focus, _ bytes: Data) -> Bool {
    guard bytes.count == Detail.size * 4 else { return false }
    return bytes.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
      rows(buffer, a) { index, row in memcmp(src.baseAddress! + index, row, Detail.w * 4) == 0 }
    }
  }
  private static func rows(
    _ buffer: CVPixelBuffer, _ a: Focus,
    check: (Int, UnsafeRawPointer) -> Bool
  ) -> Bool {
    guard a.valid, CVPixelBufferGetWidth(buffer) == a.width,
      CVPixelBufferGetHeight(buffer) == a.height,
      CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
      CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
    else { return false }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    guard stride >= a.width * 4, let base = CVPixelBufferGetBaseAddress(buffer) else {
      return false
    }
    for y in 0..<Detail.h where !check(y * Detail.w * 4, base + (a.y + y) * stride + a.x * 4) {
      return false
    }
    return true
  }
}
