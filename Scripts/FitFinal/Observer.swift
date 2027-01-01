import AppKit
import AVFoundation
import MacViewerKit
import StreamProtocol
import CoreImage
setbuf(stdout,nil)
func timeNow()->Double {ProcessInfo.processInfo.systemUptime}
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
let window=NSWindow(contentRect:NSRect(x:32,y:32,width:880,height:495),styleMask:[.titled],backing:.buffered,defer:false)
let layer=AVSampleBufferDisplayLayer()
window.title="Sill 7478 · 5K comparison"
window.contentView!.wantsLayer=true
layer.frame=window.contentView!.bounds
layer.videoGravity = .resizeAspect
window.contentView!.layer!.addSublayer(layer)
window.orderFrontRegardless()
let renderer=layer.sampleBufferRenderer
guard let host=readLine(),let code=readLine(),code.count==12,let address=Destination(host:host,port:"7478") else {exit(3)}
var last="",lastState="",enabled=false,paired=false,selected=false,tries=0,valid=false
var lastID:UInt32=0, lastPoll=0.0
let context=CIContext()
var armed=false,sent=0.0,count=0,bright=false,expect=false
var fixture: UInt32?
var activeFixture = false
var viewer:ViewerSession!
let sink=VideoSink(renderer:renderer)
viewer=ViewerSession(address:address,store:PairingStore(memoryOnly:true),sink:sink){ event in
    let t=timeNow()
    DispatchQueue.main.async {
        switch event {
        case .paired:print("paired",t)
        case .ready(let list):
            if list.locked==true || list.offConsole==true {print("locked",t);exit(5)}
            let info="\(list.desktopDisplay ?? 0) \(list.desktopDisplays ?? 0) \(list.active == .desktop)"
            if lastState != info {print("state",t,info); lastState=info}
            selected=list.active == .desktop
            let found = list.windows.first {
                $0.bundleID == "local.sill.size7478" && $0.title == "Sill 7478 Resize"
            }?.id
            if fixture != found {
                print("fixture", t, found ?? 0, list.macWindowResize == true)
                fixture = found
            }
            activeFixture = found.map { list.active == .window($0) } ?? false
        case .settings(let s):
            print("settings",t,s.settings.captureScale,s.settings.maxFPS,s.settings.bitrate)
            paired=s.sessionPaired==true
            if paired && s.settings.captureScale != 2 && !enabled { enabled=true;viewer.change(.retina(true)) }
        case .video(let w,let h,let fps,let mb):
            print("traffic",t,w,h,fps,mb)
        case .retrying:print("retry",t);exit(6)
        case .ended:print("end",t);exit(7)
        case .desktopNotice:print("notice",t)
        default:break
        }
    }
}
let panel=ViewportScreen(pixelWidth:5120,pixelHeight:2880,scale:2,phone:false,hz:60)
viewer.fit(Picture.viewport(mode:.fiveK,pixels:CGSize(width:5120,height:2880),screen:panel,fps:60))
viewer.start(code:code)
let started=timeNow()
let timer=Timer.scheduledTimer(withTimeInterval:1/120,repeats:true){ _ in
    let t=timeNow()
    if t-started>235 {exit(9)}
    if t-lastPoll > 0.050 {print("poll",t,t-lastPoll)}
    lastPoll=t
    if let pixel=renderer.displayedPixelBuffer(), let surface=CVPixelBufferGetIOSurface(pixel) {
        let id=IOSurfaceGetID(surface.takeUnretainedValue())
        let w=CVPixelBufferGetWidth(pixel),h=CVPixelBufferGetHeight(pixel)
        if lastID != id {
            print("sample",t,w,h,CVPixelBufferGetPixelFormatType(pixel))
            lastID=id
        }
        valid=w==5120 && h==2880 && selected && paired
        if armed && valid {
            var buf=[UInt8](repeating:0,count:16)
            buf.withUnsafeMutableBytes { dest in
                context.render(CIImage(cvPixelBuffer:pixel),toBitmap:dest.baseAddress!,rowBytes:8,bounds:CGRect(x:2560,y:1440,width:2,height:2),format:.BGRA8,colorSpace:CGColorSpaceCreateDeviceRGB())
            }
            let white=buf[1]>200, black=buf[1]<40
            if sent>0 && (expect ? white : black) {print("response",t,count,(t-sent)*1000);sent=0;armed=false}
            if sent==0 && armed && (white || black) {
                count+=1;expect = !white;sent=timeNow()
                print("issued",sent,count)
                viewer.input(.scroll(x:0.5,y:0.5,dx:0,dy:0.02))
            }
        }
        if sent>0 && t-sent>5.25 {print("miss",t,count);sent=0;armed=false}
    }
    if let cmd=try? String(contentsOfFile:"in",encoding:.utf8),cmd != last {
        last=cmd; print("event",timeNow(),cmd)
        if cmd=="window", let fixture {
            viewer.attach(sink, to: fixture)
            viewer.select(.window(fixture))
        }
        if cmd.hasPrefix("size "), activeFixture, let fixture, let width=Int(cmd.dropFirst(5)),
           (900...2400).contains(width) {
            viewer.resizeWindow(fixture,points:CGSize(width:width,height:width*9/16))
        }
        if cmd.hasPrefix("begin ") || cmd.hasPrefix("end ") {
            renderer.loadVideoPerformanceMetrics { m in
                if let m { print("avstats",timeNow(),cmd,m.totalNumberOfFrames,m.numberOfDroppedFrames) }
            }
        }
        if cmd=="next" && tries<1 {tries+=1;viewer.nextDisplay()}
        if cmd=="exit" {viewer.stop();exit(0)}
        if cmd.hasPrefix("tap") && valid && !armed {armed=true}
    }
}
app.run()
