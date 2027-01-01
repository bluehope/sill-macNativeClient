import Foundation
import VideoToolbox
import StreamProtocol
import XCTest

/// One generated grey field. Allow as long as the software encoder needs for the
/// keyframe, without changing the host watchdog or using the hardware encoder.
func fiveKSample() throws -> (ParameterSets, Data) {
    try hevcSample(width: 5120, height: 2880)
}

func hevcSample(width: Int32, height: Int32) throws -> (ParameterSets, Data) {
    var encoder: VTCompressionSession?
    let specification = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: false] as CFDictionary
    let create = VTCompressionSessionCreate(allocator: nil, width: width, height: height, codecType: kCMVideoCodecType_HEVC,
                                             encoderSpecification: specification, imageBufferAttributes: nil,
                                             compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                             compressionSessionOut: &encoder)
    XCTAssertEqual(create, noErr)
    let session = try XCTUnwrap(encoder)
    defer { VTCompressionSessionInvalidate(session) }
    VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
    var buffer: CVPixelBuffer?
    XCTAssertEqual(CVPixelBufferCreate(nil, Int(width), Int(height), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                        nil, &buffer), kCVReturnSuccess)
    let pixel = try XCTUnwrap(buffer)
    CVPixelBufferLockBaseAddress(pixel, [])
    for plane in 0..<CVPixelBufferGetPlaneCount(pixel) {
        let bytes = CVPixelBufferGetBytesPerRowOfPlane(pixel, plane) * CVPixelBufferGetHeightOfPlane(pixel, plane)
        if let p = CVPixelBufferGetBaseAddressOfPlane(pixel, plane) { memset(p, plane == 0 ? 96 : 128, bytes) }
    }
    CVPixelBufferUnlockBaseAddress(pixel, [])

    var output: CMSampleBuffer?
    let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixel, presentationTimeStamp: .zero,
                                                 duration: CMTime(value: 1, timescale: 30),
                                                 frameProperties: nil, infoFlagsOut: nil) { result, _, sample in
        if result == noErr { output = sample }
    }
    XCTAssertEqual(status, noErr)
    XCTAssertEqual(VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid), noErr)
    let sample = try XCTUnwrap(output)
    let format = try XCTUnwrap(CMSampleBufferGetFormatDescription(sample))
    var sets = [Data]()
    var count = 0, header: Int32 = 0
    repeat {
        var pointer: UnsafePointer<UInt8>?
        var length = 0
        XCTAssertEqual(CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
            format, parameterSetIndex: sets.count, parameterSetPointerOut: &pointer, parameterSetSizeOut: &length,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: &header), noErr)
        sets.append(Data(bytes: try XCTUnwrap(pointer), count: length))
    } while sets.count < count
    let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample))
    let length = CMBlockBufferGetDataLength(block)
    var payload = Data(count: length)
    let copy = payload.withUnsafeMutableBytes {
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
    }
    XCTAssertEqual(copy, noErr)
    return (ParameterSets(nalUnitHeaderLength: Int(header), sets: sets), payload)
}
