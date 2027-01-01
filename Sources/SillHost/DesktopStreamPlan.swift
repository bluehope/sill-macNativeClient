import StreamProtocol

/// Only one controller chooses the raster and bitrate of a Mac desktop.
/// A change of pacing or text overlay alone can be applied in place.
struct DesktopStreamPlan: Equatable {
    struct Encoding: Equatable {
        let raster: Int
        let bitrate: Int
    }

    let rate: MacStreamRate
    let encoding: Encoding
    let feedback: StreamTier?
    let paceText: Bool

    init(configured: Int, viewport: MacStreamRate = .init(), feedback: StreamTier? = nil,
         textAdmission: Bool = false) {
        self.feedback = feedback
        rate = feedback.map { MacStreamRate(motionLevel: $0.level) } ?? viewport
        encoding = Encoding(raster: rate.raster, bitrate: feedback?.target(configured) ?? configured)
        paceText = rate.paceText && !textAdmission
    }
}
