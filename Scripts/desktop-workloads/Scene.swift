import Foundation
import CoreGraphics
import CoreText

/// Virtual ticks, independent of the Mac's refresh rate. The first and last
/// quarters are quiet. The middle half carries the action.
enum Workload: String, CaseIterable {
    case still, text, mixed, covered, patch, scroll, resize, switcher

    func scene(tick: Int, count: Int, width: Int, height: Int) -> Scene {
        let start = count / 4, end = 3 * count / 4
        let step = min(max(tick - start + 1, 0), end - start)
        let active = tick >= start && tick < end
        var s = Scene(width: width, height: height)
        switch self {
        case .still: break
        case .text: s.typed = step
        case .mixed: s.movie = step
        case .covered:
            s.movie = step
            // A foreground window covers half the movie, all of it, then half
            // again. On exposure the movie is at the current tick.
            if active { s.cover = (tick == start || tick == end - 1) ? 1 : 2 }
        case .patch: s.patch = step
        case .scroll: s.offset = step * 6
        case .resize:
            let unit = min(step, end - start - step)
            let stages = min(4, (end - start) / 2)
            let n = min(stages, (unit * stages + (end-start)/2 - 1) / ((end-start)/2))
            s.width -= 2 * (width * n / (8 * stages))
            s.height -= 2 * (height * n / (8 * stages))
        case .switcher:
            s.secondWindow = active
        }
        return s
    }
}

struct Scene: Equatable {
    var width: Int
    var height: Int
    var typed = 0
    var movie: Int?
    var cover = 0
    var patch = 0
    var offset = 0
    var secondWindow = false

    var movieRect: CGRect {
        CGRect(x: width/2, y: height/4, width: width/2 - 16, height: height/2)
    }
    var patchRect: CGRect { CGRect(x: 16, y: 12, width: 64, height: 16) }

    /// Only an opaque cover hides changes. Cover placement and removal
    /// themselves must still be drawn. A partially visible movie stays live.
    var visible: Scene {
        var s = self
        if cover == 2 { s.movie = nil }
        return s
    }

    // A complete, independent repaint. The check compares these pixels with
    // the most recent emitted frame, including ticks skipped by the planner.
    func pixels() -> Data {
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
            let layout = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            let c = CGContext(data: dst.baseAddress!, width: width, height: height,
                              bitsPerComponent: 8, bytesPerRow: width * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: layout)!
            c.setShouldAntialias(false)
            func fill(_ rect: CGRect, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) {
                c.setFillColor(red: r, green: g, blue: b, alpha: 1)
                c.fill(rect)
            }
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            if secondWindow { fill(bounds, 0.22, 0.11, 0.15) }
            else { fill(bounds, 0.055, 0.10, 0.16) }
            let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
            for row in -1...(height / 20 + 1) {
                let number = row + offset / 20
                let y = 20 * row - offset % 20 + 5
                let label = row == 2 && typed > 0
                    ? "edit \(typed) " + String(repeating: "x", count: 1 + typed % 24)
                    : String(format: "%04d  let value = items[%03d]  // total += value", number, number % 37)
                let ink = number.isMultiple(of: 3) ? CGColor(red: 0.2, green: 0.85, blue: 1, alpha: 1)
                    : CGColor(gray: 0.92, alpha: 1)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink]))
                for x in stride(from: 8, to: width, by: 480) {
                    c.textPosition = CGPoint(x: x, y: y)
                    CTLineDraw(line, c)
                }
            }
            if patch != 0 {
                fill(patchRect, patch.isMultiple(of: 2) ? 0.9 : 0.15, 0.5, 0.3)
            }
            if let frame = movie {
                c.saveGState()
                c.clip(to: movieRect)
                fill(movieRect, 0.08, 0.19, 0.26)
                // A deterministic animated inset. No media assets or decoder.
                for i in 0..<18 {
                    let x = Int(movieRect.minX) + (frame * 11 + i * 43) % Int(movieRect.width)
                    let y = Int(movieRect.minY) + (frame * 7 + i * 19) % Int(movieRect.height)
                    fill(CGRect(x: x, y: y, width: 20 + i, height: 13 + i), 0.7, CGFloat(i)/20, 0.25)
                }
                c.restoreGState()
            }
            if cover > 0 {
                let rect = movieRect
                fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width * CGFloat(cover)/2,
                            height: rect.height), 0.25, 0.29, 0.35)
            }
        }
        return data
    }
}

struct RefreshPlan {
    private var last: Scene?
    mutating func refresh(_ scene: Scene) -> Bool {
        let visible = scene.visible
        guard visible != last else { return false }
        last = visible
        return true
    }
}
