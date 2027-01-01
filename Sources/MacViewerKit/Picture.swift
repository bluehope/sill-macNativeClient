import CoreGraphics
import StreamProtocol

package enum Picture {
    package static func rect(video: CGSize, in bounds: CGRect) -> CGRect {
        guard video.width > 0, video.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / video.width, bounds.height / video.height)
        let w = video.width * scale, h = video.height * scale
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    package static func position(_ p: CGPoint, in rect: CGRect, dragging: Bool) -> CGPoint? {
        guard !rect.isEmpty, dragging || rect.contains(p) else { return nil }
        return CGPoint(x: max(0, min(1, (p.x - rect.minX) / rect.width)),
                       y: max(0, min(1, (p.y - rect.minY) / rect.height)))
    }

    package enum Size: Int, CaseIterable { case fit, uhd, fiveK }

    // Sill's This Device desktop is in points and renders at 2x. The panel is
    // reported separately for the host's budget. Never resize a real Mac window.
    package static func viewport(mode: Size, pixels: CGSize, screen: ViewportScreen?, fps: Int) -> Viewport {
        let requested: CGSize
        switch mode {
        case .fit: requested = pixels
        case .uhd: requested = CGSize(width: 3840, height: 2160)
        case .fiveK: requested = CGSize(width: 5120, height: 2880)
        }
        let width = max(1, (requested.width / 2).rounded())
        let height = max(1, (requested.height / 2).rounded())
        return Viewport(width: width, height: height, scale: nil, localCursor: true, fps: fps,
                        room: ViewportRoom(width: width, height: height), screen: screen)
    }
}
