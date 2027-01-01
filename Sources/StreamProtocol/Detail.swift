import Compression
import CoreImage
import Foundation
import zlib

// A single focus region, in source pixels.
public enum Detail {
  public static let w = 768, h = 256, rows = 64
  public static let size = w * rows * 4
  public static let parts = h / rows
  public static let byteCount = size * parts
  public static let packetLimit = 48 * 1024
  private static let headerBytes = 16
  private static let magic: UInt32 = 0x3147_5250
  // A single bundle on this stream. Frame identity lives in the outer header.
  private static let channel: UInt32 = 1
  public static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
  public static func crc(_ d: Data) -> UInt32 {
    d.withUnsafeBytes {
      UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(d.count)))
    }
  }
  public static func pack(_ raw: Data, part: Int) -> Data? {
    guard raw.count == byteCount, (0..<parts).contains(part) else { return nil }
    let bytes = raw.subdata(in: part * size..<(part + 1) * size)
    var body = Data(count: packetLimit - headerBytes)
    let n = body.withUnsafeMutableBytes { dst in
      bytes.withUnsafeBytes { src in
        compression_encode_buffer(
          dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
          src.bindMemory(to: UInt8.self).baseAddress!, size, nil, COMPRESSION_LZFSE)
      }
    }
    guard n > 0 else { return nil }
    var packet = Data()
    for word in [magic, channel, UInt32(part), crc(bytes)] {
      var encoded = word.littleEndian
      withUnsafeBytes(of: &encoded) { packet.append(contentsOf: $0) }
    }
    packet.append(body.prefix(n))
    return packet
  }

  private static func unpack(_ data: Data, part: Int) -> Data? {
    guard data.count > headerBytes, data.count <= packetLimit else { return nil }
    return data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
      func word(_ i: Int) -> UInt32 {
        UInt32(littleEndian: src.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
      }
      guard word(0) == magic, word(1) == channel, Int(word(2)) == part else { return nil }
      var bytes = Data(count: size + 1)
      let n = bytes.withUnsafeMutableBytes { dst in
        compression_decode_buffer(
          dst.bindMemory(to: UInt8.self).baseAddress!, size + 1,
          src.bindMemory(to: UInt8.self).baseAddress! + headerBytes, src.count - headerBytes, nil,
          COMPRESSION_LZFSE)
      }
      guard n == size else { return nil }
      bytes.count = size
      return crc(bytes) == word(3) ? bytes : nil
    }
  }

  // Only return a complete, ordered bundle once. Reset on stream or focus changes.
  public struct Assembler {
    private var stamp: Double?
    private var pixels = Data()
    public init() {}
    public mutating func reset() { self = Self() }
    public mutating func begin(_ stamp: Double) {
      reset()
      if stamp.isFinite && stamp > 0 { self.stamp = stamp }
    }
    public mutating func receive(_ packet: Data, stamp: Double) -> Data? {
      guard stamp == self.stamp, let strip = Detail.unpack(packet, part: pixels.count / size) else {
        return nil
      }
      pixels.append(strip)
      guard pixels.count == byteCount else { return nil }
      defer { reset() }
      return pixels
    }
  }
}

public struct Focus: Equatable {
  public let x, y, width, height: Int
  public init(x: Int, y: Int, width: Int, height: Int) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
  public var valid: Bool {
    (Detail.w...16384).contains(width) && (Detail.h...16384).contains(height)
      && (0...width - Detail.w).contains(x) && (0...height - Detail.h).contains(y)
  }
}

// A bounded envelope, so a new HEVC picture cannot be covered by half a patch.
public struct TextPatch {
    public let region: Focus
    public let bgra: Data

    public init(region: Focus, bgra: Data) { self.region = region; self.bgra = bgra }

    public func encoded() -> Data? {
        guard region.valid, bgra.count == Detail.byteCount else { return nil }
        var packet = Data()
        func word(_ n: Int) {
            var value = UInt32(n).bigEndian
            withUnsafeBytes(of: &value) { packet.append(contentsOf: $0) }
        }
        for n in [region.x, region.y, region.width, region.height] { word(n) }
        for i in 0..<Detail.parts {
            guard let strip = Detail.pack(bgra, part: i) else { return nil }
            word(strip.count)
            packet.append(strip)
        }
        return packet
    }

    public static func decode(_ packet: Data, stamp: Double) -> TextPatch? {
        guard packet.count >= 32, packet.count <= 32 + Detail.parts * Detail.packetLimit else { return nil }
        var offset = 0
        func word() -> Int {
            defer { offset += 4 }
            return packet.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian) }
        }
        let region = Focus(x: word(), y: word(), width: word(), height: word())
        guard region.valid else { return nil }
        var assembler = Detail.Assembler()
        assembler.begin(stamp)
        for i in 0..<Detail.parts {
            guard offset + 4 <= packet.count else { return nil }
            let size = word()
            guard size <= Detail.packetLimit, offset + size <= packet.count else { return nil }
            let slice = Data(packet.dropFirst(offset).prefix(size))
            offset += size
            if let pixels = assembler.receive(slice, stamp: stamp), i == Detail.parts - 1, offset == packet.count {
                return TextPatch(region: region, bgra: pixels)
            }
        }
        return nil
    }
}

/// A single exact BGRA region. Keep the original lossless packet for one miss.
/// The reference is scoped to this stream, position, size and original frame.
public struct TextRegionCache {
    private var saved: TextPatch?
    private var stamp: Double?
    private var packet: Data?
    public init() {}

    public mutating func remember(_ patch: TextPatch, stamp: Double, packet: Data? = nil) {
        guard stamp.isFinite, patch.region.valid, patch.bgra.count == Detail.byteCount else { return }
        self.stamp = stamp
        saved = patch
        self.packet = packet
    }

    public func reference(_ patch: TextPatch) -> Data? {
        guard let stamp, let saved, saved.region == patch.region, saved.bgra == patch.bgra else { return nil }
        return withUnsafeBytes(of: stamp.bitPattern.bigEndian) { Data($0) }
    }

    public func resolve(_ reference: Data) -> TextPatch? {
        guard reference.count == 8, let stamp,
              reference.withUnsafeBytes({ $0.loadUnaligned(as: UInt64.self).bigEndian }) == stamp.bitPattern else { return nil }
        return saved
    }

    public func resend(_ reference: Data) -> Data? { resolve(reference) == nil ? nil : packet }
}
