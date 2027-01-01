import Foundation

var checks = 0
func check(_ condition: Bool, _ label: String) {
    checks += 1
    if !condition { print("FAIL: \(label)"); exit(1) }
}

for (w, h, ticks) in [(320, 180, 16), (514, 290, 31)] {
    for kind in Workload.allCases {
        var plan = RefreshPlan()
        var held: Data?
        var previous: Scene?
        var emitted = 0
        var changes = 0
        var suppressed = 0
        for tick in 0..<ticks {
            let s = kind.scene(tick: tick, count: ticks, width: w, height: h)
            let full = s.pixels()
            let refresh = plan.refresh(s)
            let clue = "\(kind) \(w)x\(h) tick \(tick)"
            check(s.width.isMultiple(of: 2) && s.height.isMultiple(of: 2), "even dimensions, \(clue)")
            check(refresh == (held != full), "pixel oracle, \(clue)")
            if let p = previous, let before = held {
                if p.cover == 2 && s.cover == 2 {
                    check(!refresh && p.movie != s.movie, "hidden motion suppressed, \(clue)")
                    suppressed += 1
                }
                if p.cover == 2 && s.cover == 1 {
                    var stale = s
                    stale.movie = p.movie
                    check(refresh && full != stale.pixels(), "fresh on exposure, \(clue)")
                }
                if kind == .resize && s.width != p.width {
                    check(refresh && p.height != s.height, "size transition, \(clue)")
                    changes += 1
                }
                if kind == .scroll && s.offset != p.offset {
                    let shift = 6 * w * 4
                    check(before.prefix(before.count - shift) == full.dropFirst(shift), "scroll overlap, \(clue)")
                }
                if (kind == .patch || kind == .mixed) && refresh {
                    let r = kind == .patch ? s.patchRect : s.movieRect
                    var touched = 0
                    for i in 0..<(w*h) {
                        let j = i*4
                        if before[j] == full[j] && before[j+1] == full[j+1] && before[j+2] == full[j+2] { continue }
                        touched += 1
                        if !r.contains(CGPoint(x:i%w, y:h-1-i/w)) { check(false, "outside changed region, \(clue)") }
                    }
                    check(touched > 0 && touched <= Int(r.width*r.height), "bounded change, \(clue)")
                }
            }
            if refresh { held = full; emitted += 1 }
            check(held == full, "reference image, \(clue)")
            previous = s
        }
        let active = 3*ticks/4 - ticks/4
        switch kind {
        case .still: check(emitted == 1, "static")
        case .switcher: check(emitted == 3, "switch and return")
        case .resize: check(changes == 8 && previous?.width == w && previous?.height == h, "resize back")
        case .covered: check(suppressed == active-3 && emitted == 5, "covered and uncovered")
        default: check(emitted == active + 1, "\(kind) work and rest")
        }
    }
}
print("desktop-workloads: \(checks) checks passed")
