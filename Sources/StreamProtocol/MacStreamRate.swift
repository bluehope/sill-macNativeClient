import Foundation

/// The Desktop's picture for a Mac client that puts frames before pixels (Viewport.preferMotion): while its link is behind, 2560 or
/// 1280 pixels across. The display keeps its size. From the viewer of 7547.
public struct MacStreamRate: Equatable {
    public let raster: Int

    public init(viewport: Viewport? = nil) {
        let pressure = viewport?.congestionLevel ?? 0
        let level = (0...2).contains(pressure) ? pressure : 0
        raster = viewport?.preferMotion == true ? level : 0
    }

    public func size(_ width: Int, _ height: Int) -> (Int, Int) {
        guard raster > 0, width > 0, height > 0 else { return (width, height) }
        let factor = min(1.0, (raster == 1 ? 2560.0 : 1280.0) / Double(width),
                         (raster == 1 ? 1440.0 : 720.0) / Double(height))
        return (max(2, Int(Double(width) * factor) / 2 * 2), max(2, Int(Double(height) * factor) / 2 * 2))
    }
}
