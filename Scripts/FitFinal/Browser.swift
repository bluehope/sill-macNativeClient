import WebKit
import AVFoundation
import AppKit

// Layout adapted from TailRemote b455766e scripts/experiments/serve_browser_scenario.py.
// Offline WebKit, no cookies or external navigation. Paint the action ID in the page.
@MainActor final class Browser {
    let view: WKWebView
    let queue = AVQueuePlayer()
    var loop: AVPlayerLooper!
    let movie: AVPlayerLayer
    private var issued=0
    private var played=0
    private var lastTime: Double?
    init() {
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        view=WKWebView(frame:NSRect(x:0,y:0,width:2110,height:1160),configuration:config)
        view.autoresizingMask=[.width,.height]
        movie=AVPlayerLayer(player:queue)
        movie.frame=CGRect(x:640,y:360,width:640,height:360)
        queue.isMuted=true
        let file=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("pattern.mov")
        loop=AVPlayerLooper(player:queue,templateItem:AVPlayerItem(url:file))
        view.loadHTMLString(Self.html,baseURL:nil)
    }
    func update(_ seq:Int,_ op:Int,_ tick:Int) {
        let y = op==0 ? abs(tick%360-180)*17 : 0
        issued+=1
        let log=(issued%30==0)
        view.evaluateJavaScript("movePage(\(seq),\(y))") { result,error in
            if log {
                print("BENCH web",seq,op,y,result as? String ?? "error")
            }
        }
    }
    func play(_ enabled:Bool,_ seq:Int) {
        if !enabled {
            if queue.rate != 0 { queue.pause() }
            lastTime=nil
            return
        }
        if queue.rate==0 {queue.play()}
        played+=1
        if played%24==0 {
            let t=queue.currentTime().seconds
            print("BENCH video",seq,t,movie.isReadyForDisplay,queue.rate,lastTime != t)
            lastTime=t
        }
    }
    static let html = """
    <!DOCTYPE html><html lang="ko"><meta charset="utf-8">
    <style>
    body{margin:95px 32px 0;background:#18212f;color:#f1f6ff;font:17px system-ui}
    #marker{position:fixed;bottom:24px;left:780px;width:384px;height:20px;display:flex;z-index:10}
    #marker b{flex:1}
    section{max-width:760px;min-height:78px;border-bottom:1px solid #687b8f}
    aside{position:fixed;top:88px;right:92px;width:290px;height:112px;
        background:repeating-linear-gradient(105deg,#ba31f4,#207ef4 50px,#3fed98 90px,#ba31f4 150px)}
    </style>
    <div id="marker"></div><aside></aside><main></main>
    <script>
    const marker=document.getElementById('marker'),main=document.querySelector('main');
    for(let row=1;row<=100;row++){
        const s=document.createElement('section');
        s.textContent=row+'. Studio 5K 원격 스크롤 · Text, layout and resize';
        main.append(s)
    }
    for(let i=0;i<24;i++)marker.append(document.createElement('b'));
    function movePage(id,y){
        window.scrollTo(0,y);
        const code=(id<<8)|(((id^(id>>4)^(id>>8)^(id>>12))&15)<<4)|13;
        for(let i=0;i<24;i++)marker.children[i].style.background=code&(1<<i)?'#fff':'#000';
        return [scrollY,innerWidth,innerHeight].join(',');
    }
    </script></html>
    """
}
