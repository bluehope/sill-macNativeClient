import Foundation
import AVFoundation

// Synthetic moving test pattern. 640x360 as in TailRemote's mixed fixture, no audio.
let destination = URL(fileURLWithPath: CommandLine.arguments[1])
let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
let video = AVAssetWriterInput(mediaType:.video, outputSettings:[
    AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:640, AVVideoHeightKey:360])
let input = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:video,sourcePixelBufferAttributes:[
    kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String:640, kCVPixelBufferHeightKey as String:360])
writer.add(video)
guard writer.startWriting() else { fatalError("start") }
writer.startSession(atSourceTime:.zero)
for n in 0..<180 {
    while !video.isReadyForMoreMediaData {
        guard writer.status == .writing else { fatalError("writer") }
        Thread.sleep(forTimeInterval:0.005)
    }
    var pb: CVPixelBuffer?
    let rc=CVPixelBufferPoolCreatePixelBuffer(nil,input.pixelBufferPool!,&pb)
    guard rc==0, let b=pb else {fatalError("buffer")}
    CVPixelBufferLockBaseAddress(b,[])
    let c=CGContext(data:CVPixelBufferGetBaseAddress(b),width:640,height:360,bitsPerComponent:8,
        bytesPerRow:CVPixelBufferGetBytesPerRow(b),space:CGColorSpaceCreateDeviceRGB(),
        bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
    c.setFillColor(red:0.09,green:0.13,blue:0.20,alpha:1)
    c.fill(CGRect(x:0,y:0,width:640,height:360))
    for i in 0..<56 {
        let phase=Double(n)*2*Double.pi/180 + Double(i)*0.19
        let x=Double((i*57+n*(2+i%5))%730)-45
        let y=150+120*sin(phase*Double(1+i%3))
        c.setFillColor(red:0.5+0.45*sin(phase),green:0.5+0.4*cos(phase),blue:0.78,alpha:0.85)
        c.fillEllipse(in:CGRect(x:x,y:y,width:56,height:56))
    }
    CVPixelBufferUnlockBaseAddress(b,[])
    if !input.append(b,withPresentationTime:CMTime(value:Int64(n),timescale:30)) {fatalError("append")}
}
video.markAsFinished()
let done=DispatchSemaphore(value:0)
writer.finishWriting { done.signal() }
done.wait()
guard writer.status == .completed else {fatalError("finish")}
print("640x360 H264 30 fps 180 frames")
