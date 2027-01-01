import AppKit

// Normal, resizable test window on the pre-existing laboratory display.
setbuf(stdout,nil)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
guard let screen = NSScreen.screens.first(where: { $0.localizedName == "Sill Live 7478" }) else { exit(3) }
// Deterministic minimum and text-cell rounding without using a personal shell.
final class GridWindow: NSWindow {
    var constrainToCells = false
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        guard constrainToCells else { super.setFrame(frameRect, display:flag); return }
        var frame = frameRect
        frame.size.width = max(1100, (frame.width / 10).rounded(.down) * 10)
        frame.size.height = max(640, (frame.height / 20).rounded(.down) * 20)
        super.setFrame(frame, display:flag)
    }
}
let win = GridWindow(contentRect:NSRect(x:80,y:120,width:1700,height:980),
                   styleMask:[.titled,.resizable,.closable],backing:.buffered,defer:false,screen:screen)
win.constrainToCells = CommandLine.arguments.contains("--grid")
win.title = "Sill 7478 Resize"
win.isReleasedWhenClosed = false
let view = NSTextView(frame:win.contentView!.bounds)
view.autoresizingMask = [.width,.height]
view.isEditable = false
view.font = NSFont.monospacedSystemFont(ofSize:15,weight:.regular)
view.string = (1...70).map { "Row \($0)   Studio • MacBook    창 크기 동기화    " + String(repeating:"ABC 0123456789   ",count:10) }.joined(separator:"\n")
win.contentView!.addSubview(view)
win.makeKeyAndOrderFront(nil)
let signal = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/SillFit7478/signal")
let start = ProcessInfo.processInfo.systemUptime
var last = ""
let timer = Timer.scheduledTimer(withTimeInterval:0.04,repeats:true) { _ in
    let t = ProcessInfo.processInfo.systemUptime
    let cmd = (try? String(contentsOf:signal,encoding:.utf8))?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
    if t-start>150 || cmd=="stop" || cmd=="sizeend" || !win.isVisible { exit(0) }
    if cmd != last {
        last = cmd
        if cmd.hasPrefix("resizehost"),let w=Int(cmd.dropFirst(10)),(900...2400).contains(w) {
            win.setFrame(NSRect(x:80,y:120,width:w,height:w*9/16),display:true)
        }
    }
}
let token = NotificationCenter.default.addObserver(forName:NSWindow.didResizeNotification,object:win,queue:.main) { _ in
    print("resized",ProcessInfo.processInfo.systemUptime,Int(win.frame.width),Int(win.frame.height))
}
print("ready",win.windowNumber)
app.run()
