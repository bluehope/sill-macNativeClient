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
