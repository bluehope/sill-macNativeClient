import StreamProtocol

var cases = 0
for configured in [500_000, 4_000_000, 12_000_000] {
    for motion in [nil, false, true] as [Bool?] {
        for pressure in [Int.min, -1, 0, 1, 2, 3, Int.max] {
            var view = Viewport(width: 2560, height: 1440, scale: nil)
            view.preferMotion = motion
            view.congestionLevel = pressure
            let level = (1...2).contains(pressure) ? pressure : 0
            for admission in [true, false] {
                for tier in [nil, .full, .balanced, .compact] as [StreamTier?] {
                    let plan = DesktopStreamPlan(configured: configured, viewport: .init(viewport: view),
                                                 feedback: tier, textAdmission: admission)
                    let index: Int
                    let cap: Int
                    switch tier {
                    case nil: index = motion == true ? level : 0; cap = configured
                    case .full: index = 0; cap = configured
                    case .balanced: index = 1; cap = 8_000_000
                    case .compact: index = 2; cap = 750_000
                    }
                    precondition(plan.encoding.raster == index)
                    precondition(plan.encoding.bitrate == min(cap, configured))
                    precondition(plan.paceText == (tier == nil && !admission && motion == false && level > 0))
                    precondition(plan.rate.size(5120, 2880) == [(5120, 2880), (2560, 1440), (1280, 720)][index])
                    precondition(plan.rate.size(3840, 2160) == [(3840, 2160), (2560, 1440), (1280, 720)][index])
                    precondition(plan.rate.size(640, 360) == (640, 360))
                    cases += 1
                }
            }
        }
    }
}

// An ACK to RTT handoff at the same raster must restore the configured bitrate exactly once.
let compact = MacStreamRate(motionLevel: 2)
let ack = DesktopStreamPlan(configured: 4_000_000, viewport: compact, feedback: .compact)
let rtt = DesktopStreamPlan(configured: 4_000_000, viewport: compact)
let full = DesktopStreamPlan(configured: 4_000_000)
var view = Viewport(width: 2560, height: 1440, scale: nil)
view.preferMotion = false
view.congestionLevel = 2
let paced = DesktopStreamPlan(configured: 4_000_000, viewport: .init(viewport: view))
precondition(paced.paceText && paced.encoding == full.encoding)
for _ in 0..<20 {
    var previous = full.encoding
    var changes = 0
    for plan in [ack, ack, rtt, rtt, full, paced, full] where plan.encoding != previous {
        previous = plan.encoding
        changes += 1
    }
    precondition(changes == 3 && previous == full.encoding)
}
print("PASS \(cases) stream plans and 20 repeated handoffs")
