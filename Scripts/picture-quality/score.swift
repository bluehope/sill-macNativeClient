import Foundation

// Aligned, tightly packed, opaque sRGB BGRA8 crops, in the same row order.
struct Score: Encodable {
    let width, height: Int
    let alignment: String
    let luma_mae, rgb_mae, block_ssim: Double
    let psnr_db, edge_error_pct: Double?
    let exact_luma: Bool
}

func score(_ reference: [UInt8], _ decoded: [UInt8], width: Int, height: Int) throws -> Score {
    guard width >= 10, height >= 10, reference.count == decoded.count,
          reference.count % 4 == 0, reference.count / 4 / width == height,
          (reference.count / 4).isMultiple(of: width) else { throw Failure.invalidDimensions }
    func luma(_ bytes: [UInt8], _ i: Int) -> Double {
        (19 * Double(bytes[i]) + 183 * Double(bytes[i+1]) + 54 * Double(bytes[i+2])) / 256
    }
    var shifts = [Double](repeating: 0, count: 9)
    var absolute = 0.0, squared = 0.0, rgb = 0.0, edges = 0.0, weight = 0.0
    var similarity = 0.0
    let c1 = pow(0.01 * 255.0, 2.0), c2 = pow(0.03 * 255.0, 2.0)
    // A one-pixel rim supplies neighbours for both the registration check and gradients.
    for top in stride(from: 1, to: height - 1, by: 8) {
        for left in stride(from: 1, to: width - 1, by: 8) {
            var n = 0.0, a = 0.0, b = 0.0, aa = 0.0, bb = 0.0, ab = 0.0
            for y in top..<min(top+8, height-1) {
                for x in left..<min(left+8, width-1) {
                    let i = 4 * (y * width + x)
                    let r = luma(reference, i), d = luma(decoded, i)
                    n += 1
                    a += r
                    b += d
                    aa += r*r
                    bb += d*d
                    ab += r*d
                    absolute += abs(r-d)
                    squared += (r-d)*(r-d)
                    for j in i..<(i+3) { rgb += abs(Double(reference[j]) - Double(decoded[j])) }
                    for j in [i+4, i+4*width] {
                        let gradient = luma(reference, j) - r
                        if abs(gradient) >= 35 {
                            weight += abs(gradient)
                            edges += abs(gradient - (luma(decoded, j) - d))
                        }
                    }
                    for k in shifts.indices {
                        let j = i + 4 * ((k/3 - 1) * width + k%3 - 1)
                        shifts[k] += abs(r - luma(decoded, j))
                    }
                }
            }
            let meanA = a/n, meanB = b/n
            let variance = aa/n - meanA*meanA + bb/n - meanB*meanB
            let covariance = ab/n - meanA*meanB
            let tone = (2*meanA*meanB + c1) / (meanA*meanA + meanB*meanB + c1)
            similarity += n * tone * (2*covariance + c2) / (variance + c2)
        }
    }
    let pixels = Double((width - 2) * (height - 2))
    let centre = shifts[4]
    let alignment = shifts.contains(where: { $0 < centre }) ? "shifted" :
        (shifts.filter { $0 == centre }.count > 1 ? "ambiguous" : "center")
    return Score(width: width, height: height, alignment: alignment,
                 luma_mae: absolute/pixels, rgb_mae: rgb/(3*pixels), block_ssim: similarity/pixels,
                 psnr_db: squared == 0 ? nil : 10 * log10(255 * 255 * pixels / squared),
                 edge_error_pct: weight == 0 ? nil : 100 * edges / weight, exact_luma: squared == 0)
}

enum Failure: Error { case invalidDimensions, sameFile, usage }
