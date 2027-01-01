import AppKit
import QuartzCore

final class RowsWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let frame = NSRect(x: 0, y: 0, width: 2560, height: 1440)
let win = RowsWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
win.title = "Sill 7475 Rows"
win.hasShadow = false
win.isReleasedWhenClosed = false
win.setFrame(frame, display: false)
let view = NSView(frame: frame)
view.wantsLayer = true
win.contentView = view
let image = NSImage(size: CGSize(width: 2560, height: 1728))
image.lockFocus()
NSColor(srgbRed: 0.07, green: 0.11, blue: 0.16, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: 2560, height: 1728).fill()
let font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
for i in 0..<96 {
    for j in 0..<4 {
        let n = i * 4 + j
        let color = [NSColor.white, .cyan, .orange, .systemPink, .lightGray][(i+j)%5]
        let line = String(format: "%04d  let detail = grid[%03d] + viewport.width * 0.5 // 5K | 한글 텍스트", n, n%37)
        (line as NSString).draw(at: CGPoint(x: j*640 + 4, y: i*18), withAttributes: [.font:font, .foregroundColor:color])
    }
}
image.unlockFocus()
let rows = CALayer()
rows.frame = CGRect(origin:.zero, size:image.size)
rows.contents = image.cgImage(forProposedRect:nil, context:nil, hints:nil)!
rows.contentsScale = 2
view.layer!.addSublayer(rows)
win.orderFrontRegardless()
let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/SillVideo-7475")
let start = CACurrentMediaTime()
var last = "", offset = 0, phase = 0.0
let timer = Timer.scheduledTimer(withTimeInterval: 1/60, repeats: true) { _ in
    let now = CACurrentMediaTime()
    let command = (try? String(contentsOf:root.appendingPathComponent("signal"), encoding:.utf8)) ?? ""
    if command.hasPrefix("stop") || now - start > 1800 { app.terminate(nil) }
    if command != last { last = command; phase = now }
    let y = command.hasPrefix("run") ? (Int((now - phase)*960) % 272) : 0
    if y != offset {
        offset = y
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rows.frame.origin.y = CGFloat(y - 272)
        CATransaction.commit()
    }
}
rows.frame.origin.y = -272
app.run()
