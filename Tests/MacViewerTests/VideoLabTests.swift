import Foundation
import CoreVideo
import StreamProtocol
import XCTest

final class VideoLabTests: XCTestCase {
    func testSyntheticCaptureMarker() throws {
        var raw: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 720, 30, kCVPixelFormatType_32BGRA, nil, &raw), kCVReturnSuccess)
        let image = try XCTUnwrap(raw)
        for token: UInt64 in [1, 0x0002_00000a, 0x0200_ababcd, 0xffff_ffffff] {
            LabMarker.draw(token, in: image)
            XCTAssertEqual(LabMarker.read(image),token)
        }
        // Corrupt one cell. Never turn an unreadable mark into a frame observation.
        CVPixelBufferLockBaseAddress(image, [])
        let pixel = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
        pixel[6 * CVPixelBufferGetBytesPerRow(image) + 6 * 4 + 1] ^= 255
        CVPixelBufferUnlockBaseAddress(image, [])
        XCTAssertNil(LabMarker.read(image))
    }

    func testDetailBoundedAtomicRoundTrip() throws {
        let region = Focus(x:2176, y:1312, width:5120, height:2880)
        let bytes = Data(repeating: 123, count: Detail.byteCount)
        let packet = try XCTUnwrap(TextPatch(region:region,bgra:bytes).encoded())
        let patch = try XCTUnwrap(TextPatch.decode(packet,stamp:1))
        XCTAssertEqual(patch.bgra, bytes)
        XCTAssertEqual(patch.region, region)
        XCTAssertNil(TextPatch.decode(packet.dropLast(),stamp:1))
        XCTAssertNil(TextPatch.decode(packet + Data([0]),stamp:1))
        var invalid = packet
        invalid[0] = 0xff
        XCTAssertNil(TextPatch.decode(invalid,stamp:1))
        invalid = packet
        invalid[21] ^= 1
        XCTAssertNil(TextPatch.decode(invalid,stamp:1))
        XCTAssertNil(TextPatch(region:Focus(x:1,y:0,width:768,height:256),bgra:bytes).encoded())
    }

    func testColorAndControlNegotiation() throws {
        for mode in StudioColor.allCases {
            var v = Viewport(width:2560,height:1440,scale:nil)
            v.macHEVC = mode.rawValue
            v.macText = mode == .c444
            v.macFrameAck = true
            let copy = try XCTUnwrap(Wire.decode(Viewport.self,from:Wire.encode(v)))
            XCTAssertEqual(copy.macHEVC, mode.rawValue)
            XCTAssertEqual(copy.macText, mode == .c444)
            XCTAssertEqual(copy.macFrameAck,true)
        }
        let old = Viewport(width:2560,height:1440,scale:nil)
        XCTAssertNil(old.macHEVC)
        XCTAssertNil(old.macText)
        XCTAssertNil(old.macFrameAck)
    }
}
