import AppKit
import QuartzCore
import WebKit
import PDFKit

// Use the same dense page as MacVideoLab/Rows in a real WindowServer session.
final class RowsWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ rect:NSRect,to screen:NSScreen?) -> NSRect { rect }
}
setbuf(stdout,nil)
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
func unlocked()->Bool {
    let session=CGSessionCopyCurrentDictionary() as? [String:Any]
    return session != nil && session?["CGSSessionScreenIsLocked"] as? Bool != true
}
guard unlocked() else { exit(3) }
let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/SillFit7478")
_ = FileManager.default.changeCurrentDirectoryPath(root.path)
var display:VirtualDisplay!
var id:CGDirectDisplayID=0
let start=CACurrentMediaTime()
func signal()->String { (try? String(contentsOf:root.appendingPathComponent("signal"),encoding:.utf8))?.trimmingCharacters(in:.whitespacesAndNewlines) ?? "" }
func makeWindow(_ rect:NSRect,_ name:String,_ level:Int)->RowsWindow {
    let w=RowsWindow(contentRect:rect,styleMask:.borderless,backing:.buffered,defer:false)
    w.title=name
    w.isReleasedWhenClosed=false
    w.hasShadow=false
    w.level=NSWindow.Level(rawValue:level)
    w.backgroundColor=NSColor(srgbRed:0.07,green:0.11,blue:0.16,alpha:1)
    w.contentView!.wantsLayer=true
    w.setFrame(rect,display:false)
    return w
}
@MainActor func run(_ screen:NSScreen) {
    let frame=screen.frame
    guard frame.size==CGSize(width:2560,height:1440),screen.backingScaleFactor==2,
          let mode=CGDisplayCopyDisplayMode(id), mode.pixelWidth==5120, mode.pixelHeight==2880 else {print("wrong_screen",frame);exit(4)}
    let win=makeWindow(frame,"Sill 7478 Rows",6)
    let view=win.contentView!
    win.orderFrontRegardless()
    let browser=Browser()
    let main=makeWindow(frame,"Sill 7478 Web",7)
    let web=browser.view
    main.contentView!.addSubview(web)
    web.frame=main.contentView!.bounds
    main.contentView!.layer!.addSublayer(browser.movie)
    browser.movie.isHidden=true
    let pdf=PDFView(frame:web.frame)
    pdf.autoresizingMask=[.width,.height]
    pdf.isHidden=true
    main.contentView!.addSubview(pdf)
    let pages=PDFDocument()
    let font=NSFont.monospacedSystemFont(ofSize:14,weight:.regular)
    let image=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:5120,pixelsHigh:3456,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    image.size=CGSize(width:2560,height:1728)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:image)!
    win.backgroundColor!.setFill()
    NSRect(x:0,y:0,width:2560,height:1728).fill()
    for i in 0..<96 {
        for j in 0..<4 {
            let n=i*4+j
            let color=[NSColor.white,.cyan,.orange,.systemPink,.lightGray][(i+j)%5]
            let line=String(format:"%04d  let detail = grid[%03d] + viewport.width * 0.5 // 5K | 한글 텍스트",n,n%37)
            (line as NSString).draw(at:CGPoint(x:j*640+4,y:i*18),withAttributes:[.font:font,.foregroundColor:color])
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    let rows=CALayer()
    rows.frame=CGRect(origin:.zero,size:image.size)
    rows.contents=image.cgImage!
    rows.contentsScale=2
    view.layer!.addSublayer(rows)
    let page=NSTextView(frame:NSRect(x:0,y:0,width:1100,height:1450))
    page.font=font
    page.string=(1...64).map { String(format:"%04d   Remote desktop   원격 화면과 글자 품질  •  sample %.2f   let item = lines[%d]",$0,Double($0)*0.5,$0) }.joined(separator:"\n")
    let data=page.dataWithPDF(inside:page.bounds)
    for _ in 0..<10 { if let one=PDFDocument(data:data)?.page(at:0){pages.insert(one,at:pages.pageCount)} }
    pdf.document=pages
    pdf.displayMode = .singlePageContinuous
    pdf.scaleFactor=1.6
    let stripe=CALayer()
    stripe.frame=CGRect(x:1152,y:656,width:256,height:128)
    stripe.backgroundColor=NSColor.black.cgColor
    view.layer!.addSublayer(stripe)
    stripe.isHidden=true
    var inputs=0
    _ = NSEvent.addLocalMonitorForEvents(matching:.scrollWheel) { e in
        guard e.window === win, !stripe.isHidden else {return e}
        inputs+=1
        // Trigger one deliberate discard immediately before committing the
        // final source change. Do not synthesize another repaint to recover.
        let test = signal().hasPrefix("input-loss")
        if test {
            let mode = inputs % 3
            if mode == 0 { try! Data().write(to:root.appendingPathComponent("loseKey"), options:.atomic) }
            if mode != 1 { try! Data().write(to:root.appendingPathComponent("loseLast"), options:.atomic) }
            print("fault", inputs, mode, CACurrentMediaTime())
        }
        CATransaction.begin();CATransaction.setDisableActions(true)
        stripe.backgroundColor=(inputs%2==0 ? NSColor.black : NSColor.white).cgColor
        rows.frame.origin.y=CGFloat(-272+inputs%14*18)
        CATransaction.commit()
        print("input",inputs,CACurrentMediaTime())
        return nil
    }
    var last="",op="",phase=0.0,index = -1,checks=0
    let timer=Timer.scheduledTimer(withTimeInterval:1/60,repeats:true) { _ in
        let now=CACurrentMediaTime()
        checks+=1
        if checks%20==0 && (!unlocked() || CGDisplayIsOnline(id)==0) {exit(5)}
        let cmd=signal()
        if cmd=="stop" || now-start>1500 {exit(0)}
        CATransaction.begin();CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if cmd != last {
            last=cmd; phase=now; index = -1
            op=String(cmd.split(separator:"-").first ?? "idle")
            print("action",cmd,now,win.backingScaleFactor,win.convertToBacking(win.contentView!.bounds).size)
            stripe.isHidden=op != "input"
            inputs=0;stripe.backgroundColor=NSColor.black.cgColor
            browser.movie.isHidden=op != "mixed"
            pdf.isHidden=op != "pdf"; web.isHidden = !pdf.isHidden
            browser.play(false,0)
            main.setFrame(frame,display:true)
            rows.frame.origin.y = -272
            if ["web","resize","mixed","pdf"].contains(op) { main.orderFrontRegardless() }
            else { main.orderOut(nil);win.orderFrontRegardless() }
        }
        let n=Int((now-phase)*60)
        if n==index {return}
        index=n
        let x=CGFloat((sin((now-phase)*4)+1)/2)
        switch op {
        case "scroll","burst": rows.frame.origin.y=CGFloat((n*16)%272-272)
        case "web": browser.update(n,0,n)
        case "switch":
            if (n/24)%2==1 {if !main.isVisible {main.orderFrontRegardless()}} else if main.isVisible {main.orderOut(nil)}
        case "resize","mixed":
            let w=op=="resize" ? 1400+floor(1000*x) : 1600
            main.setFrame(NSRect(x:frame.minX+(op=="mixed" ? floor(720*x):32),y:frame.minY+56,width:w,height:op=="resize" ? 850+floor(400*x):1140),display:true)
            if op=="mixed" {browser.play(true,n)} else {browser.update(n,1,n)}
        case "pdf":
            if let doc=pdf.documentView, let clip=doc.enclosingScrollView?.contentView {
                clip.scroll(to:CGPoint(x:0,y:CGFloat(n*17).truncatingRemainder(dividingBy:max(1,doc.bounds.height-clip.bounds.height))))
                if n%30==0 {print("pdf",n,clip.bounds.minY,pages.pageCount)}
            }
        default: break
        }
        if n%30==0 {print("tick",op,n,now,main.isVisible,main.frame.width,main.frame.minX)}
    }
    RunLoop.main.add(timer,forMode:.common)
    print("ready",id,mode.pixelWidth,mode.pixelHeight,win.windowNumber)
}
Task { @MainActor in
    try await Task.sleep(nanoseconds:500_000_000)
    display=try VirtualDisplay(name:"Sill Live 7478",widthPt:2560,heightPt:1440,scale:2,refreshHz:60,vendorID:0x5111,productID:0x7478,serialNum:7478)
    id=display.displayID
    let online=await display.waitUntilOnline(timeout:4)
    print("online",CGDisplayIsOnline(id),CGDisplayIsActive(id),display.availableModes())
    print("display",id,online,display.pixelSize)
    for _ in 0..<24 {
        if let sc=NSScreen.screens.first(where:{ ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value==id }) {
            run(sc)
            return
        }
        try? await Task.sleep(nanoseconds:250_000_000)
    }
    print("unavailable",id,NSScreen.screens.map{$0.frame.size})
    exit(6)
}
app.run()
