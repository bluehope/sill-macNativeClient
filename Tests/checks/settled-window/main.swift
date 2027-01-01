import CoreGraphics
import Foundation
let running = CGSize(width: 1200, height: 800)
let end = CGSize(width: 1920, height: 1080)
var watch = SettledWindowSize()
for value in [end, nil, end, running, end, .zero, end, CGSize(width: 2000, height: 900), end] {
    precondition(!watch.changed(value, from: running))
}
precondition(watch.changed(end, from: running))
for _ in 0..<20 { precondition(!watch.changed(end, from: end)) }
for width in 1...200 { precondition(!watch.changed(CGSize(width: width, height: 900), from: running)) }
print("Settled size, interrupted drag, stale size and stable dimensions passed")

var burst = ResizeBurst()
func observe(_ width: Int, _ ms: Int) -> Bool {
    burst.ready(CGSize(width:width,height:800), from:running, now:Double(ms)/1000)
}
precondition(!observe(1280,0) && !observe(1280,100))
precondition(!observe(1300,200) && !observe(1340,300) && !observe(1380,400))
for i in 5..<14 { precondition(!observe(1400+i*10,i*100)) }
precondition(observe(1540,1400)) // continued drag is bounded
precondition(!observe(1410,1500) && !observe(1450,1600))
precondition(!observe(1450,1700) && observe(1450,1800)) // final position wins
precondition(!observe(1410,1900) && !observe(1200,2000))
precondition(!observe(1410,2400) && observe(1410,2700))
print("Burst limit, cancellation and trailing size passed")
