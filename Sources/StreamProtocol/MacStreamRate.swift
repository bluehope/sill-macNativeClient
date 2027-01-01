import Foundation

/// A negotiated Mac desktop profile. Never change a display mode for pressure.
public struct MacStreamRate: Equatable {
    public let raster: Int
    public let paceText: Bool

    public init(viewport: Viewport? = nil) {
        let pressure = viewport?.congestionLevel ?? 0
        let level = (0...2).contains(pressure) ? pressure : 0
        raster = viewport?.preferMotion == true ? level : 0
        paceText = viewport?.preferMotion == false && level > 0
    }

    public init(motionLevel: Int) {
        raster = min(2, max(0, motionLevel))
        paceText = false
    }

    public func size(_ width: Int, _ height: Int) -> (Int, Int) {
        guard raster > 0, width > 0, height > 0 else { return (width, height) }
        let factor = min(1.0, (raster == 1 ? 2560.0 : 1280.0) / Double(width),
                         (raster == 1 ? 1440.0 : 720.0) / Double(height))
        return (max(2, Int(Double(width) * factor) / 2 * 2), max(2, Int(Double(height) * factor) / 2 * 2))
    }
}
